// SPDX-License-Identifier: AGPL-3.0-or-later
// Воркер загрузок больших файлов (Р304). Что запросить и проверено ли, решает ядро клиента
// (`DownloadCore`: планировщик `kitsunebi-core` и потоковая проверка ответа по адресу файла); здесь —
// сеть и запись. Ответ узла `…/verified` читается потоком, и каждая группа (16 КиБ) пишется в OPFS,
// как только сошлась с деревом: данные — в `<hex>.data` по месту, карта проверенных групп и сведения
// — в `<hex>.json`. По карте загрузка продолжается после перезагрузки страницы. Синхронная запись
// OPFS есть только в воркере.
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
	metaName,
	type Stored,
	type ToWorker,
} from '@app/kitsulan/downloads/DownloadProtocol';
import initCore, {DownloadCore} from '@pkgs/kitsulan_client_core/kitsulan_client_core';
import coreWasmUrl from '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm';

declare const self: DedicatedWorkerGlobalScope;

/** Источник пока один — узел инстанса; узлы друзей и зеркала добавятся своими номерами. */
const NODE = 1;
const TICK_MS = 1_000;
/** Ждать нового пропуска от окна; придёт раньше — продолжим сразу. */
const PASS_WAIT_MS = 60_000;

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
	/** Открытый запрос каждого источника. */
	readonly inflight: Map<number, AbortController>;
	/** Есть проверенное, не попавшее в карту на диске. */
	dirty: boolean;
}

const jobs = new Map<string, Job>();
const encoder = new TextEncoder();
let ready: Promise<unknown> | null = null;
let directory: Promise<FileSystemDirectoryHandle> | null = null;

const post = (message: FromWorker): void => self.postMessage(message);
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

async function readStored(dir: FileSystemDirectoryHandle, hex: string): Promise<Stored | null> {
	try {
		const handle = await dir.getFileHandle(metaName(hex));
		return JSON.parse(await (await handle.getFile()).text()) as Stored;
	} catch {
		return null;
	}
}

// Сначала данные на диск, потом карта: карта не обещает того, чего на диске нет.
function save(job: Job, done = false): void {
	job.data.flush();
	const stored: Stored = {
		meta: job.meta,
		snapshot: toBase64(job.core.snapshot()),
		verified: job.core.verifiedBytes(),
		done,
	};
	const bytes = encoder.encode(JSON.stringify(stored));
	job.store.truncate(0);
	job.store.write(bytes, {at: 0});
	job.store.flush();
	job.dirty = false;
}

function progress(job: Job, reason?: string): void {
	post({type: 'progress', hex: job.meta.hex, verified: job.core.verifiedBytes(), state: job.state, reason});
}

function failedToStart(hex: string, reason: string): void {
	post({type: 'progress', hex, verified: 0, state: 'failed', reason});
}

async function start(meta: DownloadMeta, passport: string): Promise<void> {
	const known = jobs.get(meta.hex);
	if (known !== undefined) {
		known.passport = passport;
		wake(known);
		return;
	}

	await loadCore();
	const dir = await folder();
	const stored = await readStored(dir, meta.hex);
	if (stored?.done) {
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
		// Тот же файл качает другая вкладка.
		failedToStart(meta.hex, error instanceof DOMException && error.name === 'NoModificationAllowedError' ? 'locked' : 'worker');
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
	const job: Job = {meta, core, data, store, passport, state: 'running', inflight: new Map(), dirty: false};
	jobs.set(meta.hex, job);
	save(job);
	core.addSource(NODE, Date.now());
	progress(job);
	pump(job);
}

// Источник ждал (занят или без пропуска) — пусть пробует сейчас.
function wake(job: Job): void {
	if (!alive(job) || job.inflight.has(NODE)) return;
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
				// Источник пока один — перехватывать хвост не у кого. С несколькими источниками запрос
				// надо оборвать, дойдя до `end`, и сказать ядру `end`.
				break;
		}
	}
}

async function request(job: Job, source: number, start: number, end: number): Promise<void> {
	// Новый запрос источнику заменяет прежний (ядро уже забыло его ответ).
	job.inflight.get(source)?.abort();
	const abort = new AbortController();
	job.inflight.set(source, abort);
	const current = () => alive(job) && job.inflight.get(source) === abort;
	const close = () => {
		job.inflight.delete(source);
	};

	try {
		const response = await fetch(`${job.meta.blobUrl}/${job.meta.hex}/verified`, {
			headers: {'Kitsunebi-Passport': job.passport, Range: `bytes=${start}-${end - 1}`},
			signal: abort.signal,
			cache: 'no-store',
		});
		if (!current()) return;

		if (response.status === 200 && response.body !== null) {
			const reader = response.body.getReader();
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
				for (const piece of pieces) job.data.write(piece.data, {at: piece.offset});
				if (pieces.length > 0) {
					job.dirty = true;
					job.state = 'running';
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
		if (response.status === 401 && error === 'passport_expired') {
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
			job.core.fail(source, 'refused', 0, now);
			finish(job, 'failed', error ?? `http_${response.status}`);
			return;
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

function stop(job: Job): void {
	jobs.delete(job.meta.hex);
	for (const abort of job.inflight.values()) abort.abort();
	job.inflight.clear();
	job.data.close();
	job.store.close();
	job.core.free();
}

function finish(job: Job, state: DownloadState, reason?: string): void {
	job.state = state;
	save(job, state === 'done');
	progress(job, reason);
	stop(job);
}

async function forget(hex: string): Promise<void> {
	const job = jobs.get(hex);
	if (job !== undefined) stop(job);
	const dir = await folder();
	for (const name of [dataName(hex), metaName(hex)]) {
		await dir.removeEntry(name).catch(() => undefined);
	}
}

async function list(): Promise<void> {
	const dir = await folder();
	const downloads: Array<{meta: DownloadMeta; verified: number; done: boolean}> = [];
	for (const job of jobs.values()) {
		downloads.push({meta: job.meta, verified: job.core.verifiedBytes(), done: false});
	}
	for await (const name of dir.keys()) {
		const hex = name.endsWith('.json') ? name.slice(0, -'.json'.length) : null;
		if (hex === null || jobs.has(hex)) continue;
		const stored = await readStored(dir, hex);
		if (stored !== null) downloads.push({meta: stored.meta, verified: stored.verified, done: stored.done});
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

self.addEventListener('message', (event: MessageEvent<ToWorker>) => {
	const message = event.data;
	const failed = (hex: string) => (error: unknown) => {
		console.warn('[kitsulan] загрузка', hex, error);
		failedToStart(hex, 'worker');
	};
	switch (message.type) {
		case 'start':
			start(message.meta, message.passport).catch(failed(message.meta.hex));
			break;
		case 'pass': {
			const job = jobs.get(message.hex);
			if (job === undefined) break;
			job.passport = message.passport;
			wake(job);
			break;
		}
		case 'pause': {
			const job = jobs.get(message.hex);
			if (job === undefined) break;
			job.state = 'paused';
			save(job);
			progress(job);
			stop(job);
			break;
		}
		case 'forget':
			forget(message.hex).catch(failed(message.hex));
			break;
		case 'list':
			list().catch((error: unknown) => console.warn('[kitsulan] загрузки', error));
			break;
	}
});
