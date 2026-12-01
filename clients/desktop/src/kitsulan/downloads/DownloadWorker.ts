// SPDX-License-Identifier: AGPL-3.0-or-later
// Воркер загрузок больших файлов (Р304). Что запросить и проверено ли, решает ядро клиента
// (`DownloadCore`: планировщик `kitsunebi-core` и потоковая проверка ответа по адресу файла); здесь —
// сеть и запись. Ответ узла `…/verified` читается потоком, и каждая группа (16 КиБ) пишется в OPFS,
// как только сошлась с деревом: данные — в `<hex>.data` по месту, карта проверенных групп и сведения
// — в `<hex>.json`. По карте загрузка продолжается после перезагрузки страницы. Синхронная запись
// OPFS есть только в воркере.
//
// Вкладки и фреймы учётных записей (Р305): у каждого окна свой воркер, а загрузку качает один — тот,
// что держит её блокировку (Web Locks). Он рассылает ход по `BroadcastChannel`, остальные передают его
// своим окнам и стоят в очереди за блокировкой: закрылась держащая вкладка — следующая подхватывает
// загрузку с места по карте. Команды окна, чей воркер загрузку не держит, уходят держащему.
//
// Устройство OPFS — по образцу sendblob (https://github.com/hboisgibault/sendblob, `src/file.rs`,
// `src/store.rs`, Apache-2.0): файл сразу во весь размер (место занято или его нет), запись
// проверенных частей по месту, карта готового рядом. Переписано без iroh-blobs.

import {resolveWorkerAssetUrl} from '@app/features/platform/utils/WorkerAssetUrl';
import {
	DOWNLOADS_DIR,
	type DownloadMeta,
	type DownloadState,
	dataName,
	type FromWorker,
	type Listed,
	lockName,
	metaName,
	PEERS_CHANNEL,
	type Peer,
	type Stored,
	type ToWorker,
} from '@app/kitsulan/downloads/DownloadProtocol';
import initCore, {DownloadCore} from '@pkgs/kitsulan_client_core/kitsulan_client_core';
import coreWasmUrl from '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm';

declare const self: DedicatedWorkerGlobalScope;

/** Узел инстанса — источник 1; зеркала публичного файла (В3) — следующими номерами. */
const NODE = 1;
const TICK_MS = 1_000;
/** Ждать нового пропуска от окна; придёт раньше — продолжим сразу. */
const PASS_WAIT_MS = 60_000;
/** Команда держащему загрузку: сколько ждать его хода и сколько раз пробовать. */
const ACK_MS = 500;
const ATTEMPTS = 5;

type Step =
	| {readonly kind: 'request'; readonly source: number; readonly start: number; readonly end: number}
	| {readonly kind: 'shorten'; readonly source: number; readonly end: number}
	| {readonly kind: 'done'}
	| {readonly kind: 'give_up'};

interface Piece {
	readonly offset: number;
	readonly data: Uint8Array;
}

interface Job {
	readonly meta: DownloadMeta;
	readonly core: DownloadCore;
	readonly data: FileSystemSyncAccessHandle;
	readonly store: FileSystemSyncAccessHandle;
	passport: string;
	state: DownloadState;
	/** Источники: номер → адрес (`…/blob` узла или `…/v1/public` узла и зеркал). */
	readonly sources: Map<number, string>;
	/** Отказавшие насовсем: отказали все — загрузка не удалась. */
	readonly refused: Set<number>;
	/** Перехват хвоста: источнику хватит байтов до этого места — дальше запрос обрывается. */
	readonly cuts: Map<number, number>;
	/** Открытый запрос каждого источника. */
	readonly inflight: Map<number, AbortController>;
	/** Есть проверенное, не попавшее в карту на диске. */
	dirty: boolean;
	/** Отпустить блокировку загрузки. */
	readonly release: () => void;
}

const jobs = new Map<string, Job>();
/** Загрузки других вкладок, за чьей блокировкой стоим в очереди. */
const watching = new Set<string>();
/** Ждём хода от держащего загрузку после своей команды. */
const acks = new Map<string, () => void>();
const channel = new BroadcastChannel(PEERS_CHANNEL);
const encoder = new TextEncoder();
let ready: Promise<unknown> | null = null;
let directory: Promise<FileSystemDirectoryHandle> | null = null;

const post = (message: FromWorker): void => self.postMessage(message);
const broadcast = (message: Peer): void => channel.postMessage(message);
const alive = (job: Job): boolean => jobs.get(job.meta.hex) === job;

function loadCore(): Promise<unknown> {
	ready ??= initCore({module_or_path: resolveWorkerAssetUrl(coreWasmUrl)});
	return ready;
}

function folder(): Promise<FileSystemDirectoryHandle> {
	directory ??= navigator.storage.getDirectory().then((root) => root.getDirectoryHandle(DOWNLOADS_DIR, {create: true}));
	return directory;
}

const bytesOfHex = (hex: string): Uint8Array => Uint8Array.from(hex.match(/../gu) ?? [], (pair) => Number.parseInt(pair, 16));

function toBase64(bytes: Uint8Array): string {
	let text = '';
	for (let at = 0; at < bytes.length; at += 0x8000) {
		text += String.fromCharCode(...bytes.subarray(at, at + 0x8000));
	}
	return btoa(text);
}

const fromBase64 = (text: string): Uint8Array => Uint8Array.from(atob(text), (char) => char.charCodeAt(0));

const STATES: ReadonlyArray<Stored['state']> = ['active', 'paused', 'done', 'failed'];

// Сведения с диска; без понятного состояния (запись другого формата) — «на паузе»: продолжить или удалить.
async function readStored(dir: FileSystemDirectoryHandle, hex: string): Promise<Stored | null> {
	try {
		const handle = await dir.getFileHandle(metaName(hex));
		const stored = JSON.parse(await (await handle.getFile()).text()) as Partial<Stored>;
		if (stored.meta === undefined || typeof stored.snapshot !== 'string') return null;
		return {
			meta: stored.meta,
			snapshot: stored.snapshot,
			verified: stored.verified ?? 0,
			state: stored.state !== undefined && STATES.includes(stored.state) ? stored.state : 'paused',
			reason: stored.reason,
			passport: stored.passport ?? '',
		};
	} catch {
		return null;
	}
}

function writeTo(handle: FileSystemSyncAccessHandle, stored: Stored): void {
	const bytes = encoder.encode(JSON.stringify(stored));
	handle.truncate(0);
	handle.write(bytes, {at: 0});
	handle.flush();
}

// Сначала данные на диск, потом карта: карта не обещает того, чего на диске нет. Состояние тоже на
// диске: отказ узла после перезагрузки — «не удалось», а `active` подхватит другая вкладка.
function save(job: Job, state: Stored['state'] = 'active', reason?: string): void {
	job.data.flush();
	writeTo(job.store, {
		meta: job.meta,
		snapshot: toBase64(job.core.snapshot()),
		verified: job.core.verifiedBytes(),
		state,
		reason,
		passport: job.passport,
	});
	job.dirty = false;
}

function progress(job: Job, reason?: string): void {
	const verified = job.core.verifiedBytes();
	post({type: 'progress', hex: job.meta.hex, verified, state: job.state, reason});
	broadcast({type: 'progress', meta: job.meta, verified, state: job.state, reason});
}

function failedToStart(hex: string, reason: string): void {
	post({type: 'progress', hex, verified: 0, state: 'failed', reason});
}

/**
 * Взять блокировку загрузки, если она свободна: `true` — взята, и `body` идёт под ней до конца;
 * `false` — её держит другой воркер.
 */
function tryLock(hex: string, body: () => Promise<void>): Promise<boolean> {
	return new Promise((resolve) => {
		navigator.locks
			.request(lockName(hex), {ifAvailable: true}, async (lock) => {
				resolve(lock !== null);
				if (lock !== null) await body();
			})
			.catch((error: unknown) => {
				console.warn('[kitsulan] загрузка', hex, error);
				resolve(false);
			});
	});
}

/**
 * Команда загрузке, которую этот воркер не качает: свободна — выполнить здесь (`local`, под её
 * блокировкой), занята — послать держащему и ждать его хода. Блокировку на миг берёт и тот, кто стоит в
 * очереди, чтобы проверить состояние, — поэтому без ответа пробуем снова.
 */
async function command(hex: string, message: Peer, local: () => Promise<void>): Promise<void> {
	for (let attempt = 0; attempt < ATTEMPTS; attempt++) {
		if (await tryLock(hex, local)) return;
		const acked = new Promise<boolean>((resolve) => {
			const timer = setTimeout(() => {
				acks.delete(hex);
				resolve(false);
			}, ACK_MS);
			acks.set(hex, () => {
				clearTimeout(timer);
				acks.delete(hex);
				resolve(true);
			});
		});
		broadcast(message);
		if (await acked) return;
	}
	console.warn('[kitsulan] загрузка: команда не дошла', hex, message.type);
}

/** Встать в очередь за блокировкой загрузки другой вкладки: та закроется посреди загрузки — продолжим здесь. */
function watch(hex: string): void {
	if (jobs.has(hex) || watching.has(hex)) return;
	watching.add(hex);
	navigator.locks
		.request(lockName(hex), async () => {
			watching.delete(hex);
			const stored = await readStored(await folder(), hex);
			if (stored?.state === 'active') await run(stored.meta, stored.passport);
		})
		.catch((error: unknown) => {
			watching.delete(hex);
			console.warn('[kitsulan] загрузка', hex, error);
		});
}

/** Качать под блокировкой: обещание кончается, когда загрузка остановилась (пауза, конец, отказ). */
async function run(meta: DownloadMeta, passport: string): Promise<void> {
	await loadCore();
	const dir = await folder();
	const stored = await readStored(dir, meta.hex);
	if (stored?.state === 'done') {
		post({type: 'progress', hex: meta.hex, verified: meta.size, state: 'done'});
		return;
	}

	let data: FileSystemSyncAccessHandle | null = null;
	let store: FileSystemSyncAccessHandle | null = null;
	try {
		data = await (await dir.getFileHandle(dataName(meta.hex), {create: true})).createSyncAccessHandle();
		store = await (await dir.getFileHandle(metaName(meta.hex), {create: true})).createSyncAccessHandle();
	} catch (error) {
		data?.close();
		console.warn('[kitsulan] загрузка: файл OPFS не открылся', meta.hex, error);
		failedToStart(meta.hex, 'worker');
		return;
	}

	// Файл сразу во весь размер: места не хватит — узнаём до начала, а не на середине.
	try {
		if (data.getSize() !== meta.size) data.truncate(meta.size);
	} catch (error) {
		data.close();
		store.close();
		failedToStart(meta.hex, error instanceof DOMException && error.name === 'QuotaExceededError' ? 'no_space' : 'worker');
		return;
	}

	const snapshot = stored === null ? undefined : fromBase64(stored.snapshot);
	const core = new DownloadCore(bytesOfHex(meta.hex), meta.size, snapshot, Date.now());
	let release = (): void => undefined;
	const stopped = new Promise<void>((resolve) => {
		release = resolve;
	});
	const sources = new Map<number, string>([[NODE, meta.blobUrl]]);
	(meta.mirrors ?? []).forEach((mirror, index) => sources.set(NODE + 1 + index, mirror));
	const job: Job = {
		meta,
		core,
		data,
		store,
		passport,
		state: 'running',
		sources,
		refused: new Set(),
		cuts: new Map(),
		inflight: new Map(),
		dirty: false,
		release,
	};
	jobs.set(meta.hex, job);
	save(job);
	for (const source of sources.keys()) core.addSource(source, Date.now());
	progress(job);
	pump(job);
	return stopped;
}

// Новый пропуск — от окна или от другой вкладки: ждавший источник пробует сейчас.
function refresh(job: Job, passport: string): void {
	job.passport = passport;
	job.dirty = true;
	if (job.inflight.has(NODE)) {
		progress(job);
		return;
	}
	job.state = 'running';
	job.core.fail(NODE, 'busy', 0, Date.now());
	progress(job);
	pump(job);
}

// Исполнить шаги ядра.
function pump(job: Job): void {
	if (!alive(job)) return;
	for (const step of job.core.poll() as Array<Step>) {
		switch (step.kind) {
			case 'request':
				void request(job, step.source, step.start, step.end);
				break;
			case 'done':
				finish(job, 'done');
				return;
			case 'give_up':
				finish(job, 'failed', 'gave_up');
				return;
			case 'shorten':
				// Хвост перехватил другой источник: дойдя до `end`, запрос обрывается (`request`).
				job.cuts.set(step.source, step.end);
				break;
		}
	}
}

async function request(job: Job, source: number, start: number, end: number): Promise<void> {
	// Новый запрос источнику заменяет прежний (ядро уже забыло его ответ).
	job.inflight.get(source)?.abort();
	job.cuts.delete(source);
	const abort = new AbortController();
	job.inflight.set(source, abort);
	const base = job.sources.get(source) ?? job.meta.blobUrl;
	// Пропуск — только узлу инстанса и только у файла под паспортом.
	const passport = source === NODE ? job.passport : '';
	const current = () => alive(job) && job.inflight.get(source) === abort;
	const close = () => {
		job.inflight.delete(source);
	};

	try {
		const response = await fetch(`${base}/${job.meta.hex}/verified`, {
			// Публичный файл (Р307) — без пропуска: лишний заголовок узел не просит, а CORS его не пустит.
			headers: {
				Range: `bytes=${start}-${end - 1}`,
				...(passport !== '' && {'Kitsunebi-Passport': passport}),
			},
			signal: abort.signal,
			cache: 'no-store',
		});
		if (!current()) return;

		if (response.status === 200 && response.body !== null) {
			const reader = response.body.getReader();
			let reached = start;
			for (;;) {
				const {done, value} = await reader.read();
				if (!current()) return;
				if (done) break;

				let pieces: Array<Piece>;
				try {
					pieces = job.core.receive(source, value, Date.now()) as Array<Piece>;
				} catch (error) {
					// Байты не те: ядро уже велело источнику остыть, остаток попросится снова.
					console.warn('[kitsulan] загрузка: ответ не сошёлся', job.meta.hex, error);
					close();
					abort.abort();
					pump(job);
					return;
				}
				for (const piece of pieces) {
					job.data.write(piece.data, {at: piece.offset});
					reached = Math.max(reached, piece.offset + piece.data.length);
				}
				if (pieces.length > 0) {
					job.dirty = true;
					job.state = 'running';
				}
				// Остаток после `cut` взял другой источник: дальше не читать.
				const cut = job.cuts.get(source);
				if (cut !== undefined && reached >= cut) {
					abort.abort();
					break;
				}
				pump(job);
			}
			close();
			job.core.end(source, Date.now());
			pump(job);
			return;
		}

		void response.body?.cancel();
		close();
		const error = response.headers.get('kitsunebi-error');
		const now = Date.now();
		if (source === NODE && response.status === 401 && error === 'passport_expired') {
			// Пропуск кончился: окно возьмёт у ядра новый и пришлёт `pass`.
			job.core.fail(source, 'busy', PASS_WAIT_MS, now);
			job.state = 'waiting';
			progress(job, 'passport');
			post({type: 'need_pass', hex: job.meta.hex, channelId: job.meta.channelId});
		} else if (response.status === 503 || response.status === 429) {
			// Копии на узле нет — он собирает её из роя и просит зайти позже.
			const seconds = Number(response.headers.get('retry-after') ?? '5');
			job.core.fail(source, 'busy', (Number.isFinite(seconds) ? seconds : 5) * 1_000, now);
			job.state = 'waiting';
			progress(job, error ?? 'busy');
		} else if (response.status >= 400 && response.status < 500) {
			// Источник отказал насовсем; не удалась загрузка — когда отказали все.
			job.core.fail(source, 'refused', 0, now);
			job.refused.add(source);
			if (job.refused.size >= job.sources.size) {
				finish(job, 'failed', error ?? `http_${response.status}`);
				return;
			}
		} else {
			broken(job, source, now);
		}
	} catch {
		if (!current()) return;
		close();
		broken(job, source, Date.now());
	}
	pump(job);
}

// Связь оборвалась или узел ответил ошибкой: источник остывает и пробует снова.
function broken(job: Job, source: number, now: number): void {
	job.core.fail(source, 'broken', 0, now);
	job.state = 'waiting';
	progress(job, 'broken');
}

// Закрыть загрузку; блокировку отпускает `job.release()` — после того, как состояние на диске.
function close(job: Job): void {
	jobs.delete(job.meta.hex);
	for (const abort of job.inflight.values()) abort.abort();
	job.inflight.clear();
	job.data.close();
	job.store.close();
	job.core.free();
}

function finish(job: Job, state: 'done' | 'failed', reason?: string): void {
	job.state = state;
	save(job, state, state === 'failed' ? (reason ?? 'failed') : undefined);
	progress(job, reason);
	close(job);
	job.release();
}

function pause(job: Job): void {
	job.state = 'paused';
	save(job, 'paused');
	progress(job);
	close(job);
	job.release();
}

// Удалить файлы загрузки. Своя загрузка — под её же блокировкой: стоящий в очереди не подхватит
// удаляемое.
async function remove(hex: string): Promise<void> {
	const job = jobs.get(hex);
	if (job !== undefined) close(job);
	const dir = await folder();
	for (const name of [dataName(hex), metaName(hex)]) {
		await dir.removeEntry(name).catch(() => undefined);
	}
	job?.release();
	post({type: 'removed', hex});
	broadcast({type: 'removed', hex});
}

// Пауза загрузки, которую никто не качает (её вкладка закрылась): на диске — `paused`, чтобы её не
// подхватили.
async function pauseIdle(hex: string): Promise<void> {
	const dir = await folder();
	const stored = await readStored(dir, hex);
	if (stored === null) return;
	if (stored.state === 'active') {
		const handle = await (await dir.getFileHandle(metaName(hex))).createSyncAccessHandle();
		try {
			writeTo(handle, {...stored, state: 'paused'});
		} finally {
			handle.close();
		}
	}
	const state = stored.state === 'active' ? 'paused' : stored.state;
	post({type: 'progress', hex, verified: stored.verified, state, reason: stored.reason});
	broadcast({type: 'progress', meta: stored.meta, verified: stored.verified, state, reason: stored.reason});
}

async function list(): Promise<void> {
	const dir = await folder();
	const held = new Set(((await navigator.locks.query()).held ?? []).map((lock) => lock.name));
	const downloads: Array<Listed> = [];
	for (const job of jobs.values()) {
		downloads.push({meta: job.meta, verified: job.core.verifiedBytes(), state: job.state});
	}
	for await (const name of dir.keys()) {
		const hex = name.endsWith('.json') ? name.slice(0, -'.json'.length) : null;
		if (hex === null || jobs.has(hex)) continue;
		// Качает другая вкладка: её ход придёт по каналу, а мы — в очередь за блокировкой.
		if (held.has(lockName(hex))) watch(hex);
		const stored = await readStored(dir, hex);
		if (stored === null) continue;
		const state: DownloadState =
			stored.state === 'active' ? (held.has(lockName(hex)) ? 'running' : 'paused') : stored.state;
		downloads.push({meta: stored.meta, verified: stored.verified, state, reason: stored.reason});
	}
	post({type: 'list', downloads});
}

setInterval(() => {
	const now = Date.now();
	for (const job of [...jobs.values()]) {
		job.core.tick(now);
		if (job.dirty) save(job);
		progress(job);
		pump(job);
	}
}, TICK_MS);

channel.addEventListener('message', (event: MessageEvent<Peer>) => {
	const message = event.data;
	switch (message.type) {
		case 'progress': {
			const {meta, verified, state, reason} = message;
			acks.get(meta.hex)?.();
			post({type: 'progress', hex: meta.hex, verified, state, reason, meta});
			if (state === 'running' || state === 'waiting') watch(meta.hex);
			break;
		}
		case 'removed':
			acks.get(message.hex)?.();
			post({type: 'removed', hex: message.hex});
			break;
		// Команды держащему загрузку; не наша — молчим.
		case 'resume': {
			const job = jobs.get(message.hex);
			if (job !== undefined) refresh(job, message.passport);
			break;
		}
		case 'pause': {
			const job = jobs.get(message.hex);
			if (job !== undefined) pause(job);
			break;
		}
		case 'forget':
			if (jobs.has(message.hex)) void remove(message.hex);
			break;
	}
});

self.addEventListener('message', (event: MessageEvent<ToWorker>) => {
	const message = event.data;
	const failed = (hex: string) => (error: unknown) => {
		console.warn('[kitsulan] загрузка', hex, error);
		failedToStart(hex, 'worker');
	};
	switch (message.type) {
		case 'start': {
			const {meta, passport} = message;
			const job = jobs.get(meta.hex);
			if (job !== undefined) refresh(job, passport);
			else
				command(meta.hex, {type: 'resume', hex: meta.hex, passport}, () => run(meta, passport)).catch(
					failed(meta.hex),
				);
			break;
		}
		case 'pass': {
			const job = jobs.get(message.hex);
			if (job !== undefined) refresh(job, message.passport);
			break;
		}
		case 'pause': {
			const job = jobs.get(message.hex);
			if (job !== undefined) pause(job);
			else command(message.hex, message, () => pauseIdle(message.hex)).catch(failed(message.hex));
			break;
		}
		case 'forget':
			if (jobs.has(message.hex)) remove(message.hex).catch(failed(message.hex));
			else command(message.hex, message, () => remove(message.hex)).catch(failed(message.hex));
			break;
		case 'list':
			list().catch((error: unknown) => console.warn('[kitsulan] загрузки', error));
			break;
	}
});
