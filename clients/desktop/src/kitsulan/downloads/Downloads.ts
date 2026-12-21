// SPDX-License-Identifier: AGPL-3.0-or-later
// Загрузки больших файлов (Р304) в окне: список для панели загрузок, пропуск в рой для воркера,
// сохранение готового на диск. Качает воркер (`DownloadWorker.ts`): проверяет каждую группу по адресу
// файла и пишет в OPFS; после перезагрузки страницы загрузки остаются в списке и продолжаются с места.
// Во всех вкладках и фреймах учётных записей список один (Р305): загрузку качает одна вкладка, остальные
// видят её ход и управляют ею через свои воркеры.
//
// «Скачать» у большого вложения идёт сюда, а не прямой ссылкой: так файл в гигабайты не начинается
// заново после обрыва, а испорченный кусок не попадает на диск.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {supportsShowSaveFilePicker} from '@app/features/platform/types/Browser';
import {
	DOWNLOADS_DIR,
	type DownloadMeta,
	type DownloadState,
	dataName,
	type FromWorker,
	type ToWorker,
} from '@app/kitsulan/downloads/DownloadProtocol';
import {type AttachmentLike, largeFile, swarmPass} from '@app/kitsulan/files/SwarmPass';
import {currentFilesUrl, currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {makeAutoObservable, observable, runInAction} from 'mobx';

/** Запись списка неизменяема: каждый ход — новая запись. Так `meta` остаётся простым объектом и уходит
 * воркеру как есть (наблюдаемый MobX `postMessage` не копирует). */
export interface DownloadItem {
	readonly meta: DownloadMeta;
	readonly verified: number;
	readonly state: DownloadState;
	/** Почему стоит или не вышло: `no_space`, `passport`, `recalling`, `http_404` и т. п. */
	readonly reason?: string;
	/** Скорость, байт в секунду (сглаженная); не качается — 0. */
	readonly rate: number;
	/** Когда пришёл прошлый ход — для скорости. */
	readonly seenAtMs: number;
}

type Change = Partial<Omit<DownloadItem, 'meta'>>;

class Downloads {
	readonly items = observable.map<string, DownloadItem>({}, {deep: false});
	private worker: Worker | null = null;
	private loaded = false;

	constructor() {
		makeAutoObservable<Downloads, 'worker' | 'loaded'>(this, {worker: false, loaded: false}, {autoBind: true});
	}

	/** Новые сверху. */
	get list(): Array<DownloadItem> {
		return [...this.items.values()].sort((a, b) => b.meta.createdAtMs - a.meta.createdAtMs);
	}

	/** Сколько качается или ждёт. */
	get active(): number {
		return this.list.filter((item) => item.state === 'running' || item.state === 'waiting').length;
	}

	/** Загрузки с прошлого раза — из OPFS. */
	load(): void {
		if (this.loaded || !supported()) return;
		this.loaded = true;
		this.send({type: 'list'});
	}

	/** Можно ли качать это вложение загрузчиком: большой файл узла, браузер умеет OPFS. */
	canDownload(attachment: AttachmentLike): boolean {
		return supported() && largeFile(attachment) !== null;
	}

	/** «Скачать» большое вложение; уже скачано — сразу сохранить на диск. */
	async start(attachment: AttachmentLike): Promise<'started' | 'saved'> {
		const file = largeFile(attachment);
		if (file === null || !supported()) throw new Error('вложение не качается загрузчиком');
		const known = this.items.get(file.hex);
		if (known?.state === 'done') {
			await this.save(file.hex);
			return 'saved';
		}
		const meta: DownloadMeta = known?.meta ?? {
			hex: file.hex,
			size: attachment.size,
			name: attachment.filename,
			blobUrl: file.blobUrl,
			channelId: file.channelId.toString(),
			instance: RuntimeConfig.apiEndpoint,
			createdAtMs: Date.now(),
		};
		runInAction(() => {
			this.items.set(file.hex, {meta, verified: known?.verified ?? 0, state: 'running', rate: 0, seenAtMs: Date.now()});
		});
		this.send({type: 'start', meta, passport: await swarmPass(file, true)});
		return 'started';
	}

	/** Можно ли качать файл релиза загрузчиком: большой, браузер умеет OPFS (Р307). */
	canDownloadPublic(size: number): boolean {
		return supported() && currentFilesUrl() !== null && size >= currentLargeAttachmentBytes();
	}

	/**
	 * «Скачать» файл релиза (Р307) — публичный, без пропуска: узел отдаёт его по адресу
	 * (`{files_url}/v1/public/{hex}`). Уже скачан — сразу сохранить на диск.
	 */
	async startPublic(file: {
		readonly hex: string;
		readonly size: number;
		readonly name: string;
		/** Зеркала (В3): адреса API узлов — качается со всех сразу. */
		readonly mirrors?: ReadonlyArray<string>;
	}): Promise<'started' | 'saved'> {
		const filesUrl = currentFilesUrl();
		if (filesUrl === null || !supported()) throw new Error('публичный файл не качается загрузчиком');
		const known = this.items.get(file.hex);
		if (known?.state === 'done') {
			await this.save(file.hex);
			return 'saved';
		}
		const meta: DownloadMeta = known?.meta ?? {
			hex: file.hex,
			size: file.size,
			name: file.name,
			blobUrl: `${filesUrl}/v1/public`,
			mirrors: (file.mirrors ?? []).map((mirror) => `${mirror}/v1/public`),
			channelId: '',
			instance: RuntimeConfig.apiEndpoint,
			createdAtMs: Date.now(),
		};
		runInAction(() => {
			this.items.set(file.hex, {meta, verified: known?.verified ?? 0, state: 'running', rate: 0, seenAtMs: Date.now()});
		});
		this.send({type: 'start', meta, passport: ''});
		return 'started';
	}

	/** Продолжить загрузку на паузе или после ошибки. */
	async resume(hex: string): Promise<void> {
		const item = this.items.get(hex);
		if (item === undefined || item.state === 'done') return;
		this.update(hex, {state: 'running', reason: undefined});
		const passport =
			item.meta.channelId === ''
				? ''
				: await swarmPass({blobUrl: item.meta.blobUrl, channelId: BigInt(item.meta.channelId), hex}, true);
		this.send({type: 'start', meta: item.meta, passport});
	}

	pause(hex: string): void {
		this.send({type: 'pause', hex});
	}

	/** Убрать из списка вместе с данными в OPFS (сохранённое на диск остаётся). */
	remove(hex: string): void {
		this.items.delete(hex);
		this.send({type: 'forget', hex});
	}

	/** Сохранить готовый файл на диск. */
	async save(hex: string): Promise<void> {
		const item = this.items.get(hex);
		if (item?.state !== 'done') return;
		const dir = await (await navigator.storage.getDirectory()).getDirectoryHandle(DOWNLOADS_DIR);
		const file = await (await dir.getFileHandle(dataName(hex))).getFile();

		// Chromium: куда сохранить, спрашивает сам браузер, и файл идёт на диск потоком.
		if (supportsShowSaveFilePicker(window) && typeof window.showSaveFilePicker === 'function') {
			let handle: FileSystemFileHandle;
			try {
				handle = await window.showSaveFilePicker({suggestedName: item.meta.name});
			} catch (error) {
				if (error instanceof DOMException && error.name === 'AbortError') return;
				throw error;
			}
			await file.stream().pipeTo(await handle.createWritable());
			return;
		}

		// Остальные: ссылка на файл OPFS — браузер копирует его в «Загрузки».
		const url = URL.createObjectURL(file);
		const anchor = document.createElement('a');
		anchor.href = url;
		anchor.download = item.meta.name;
		anchor.rel = 'noopener noreferrer';
		anchor.dataset.routerIgnore = 'true';
		anchor.click();
		window.setTimeout(() => URL.revokeObjectURL(url), 60_000);
	}

	private update(hex: string, change: Change): void {
		const item = this.items.get(hex);
		if (item !== undefined) this.items.set(hex, {...item, ...change});
	}

	private send(message: ToWorker): void {
		if (this.worker === null) {
			this.worker = new Worker(
				new URL(/* webpackChunkName: "kitsulan-download.worker" */ './DownloadWorker.ts', import.meta.url),
				{type: 'module'},
			);
			this.worker.onmessage = (event: MessageEvent<FromWorker>) => this.receive(event.data);
		}
		this.worker.postMessage(message);
	}

	private receive(message: FromWorker): void {
		switch (message.type) {
			case 'progress': {
				const item = this.items.get(message.hex);
				if (item === undefined) {
					// Загрузка другой вкладки, о которой это окно ещё не знало.
					const {meta} = message;
					if (meta === undefined || meta.instance !== RuntimeConfig.apiEndpoint) return;
					const {verified, state, reason} = message;
					this.items.set(meta.hex, {meta, verified, state, reason, rate: 0, seenAtMs: Date.now()});
					return;
				}
				const now = Date.now();
				const seconds = (now - item.seenAtMs) / 1_000;
				let rate = 0;
				if (message.state === 'running' && seconds > 0 && message.verified >= item.verified) {
					const latest = (message.verified - item.verified) / seconds;
					rate = item.rate === 0 ? latest : item.rate * 0.7 + latest * 0.3;
				}
				this.update(message.hex, {
					verified: message.verified,
					state: message.state,
					reason: message.reason,
					rate,
					seenAtMs: now,
				});
				return;
			}
			case 'removed':
				this.items.delete(message.hex);
				return;
			case 'need_pass': {
				const item = this.items.get(message.hex);
				if (item === undefined) return;
				swarmPass({blobUrl: item.meta.blobUrl, channelId: BigInt(message.channelId), hex: message.hex}, true)
					.then((passport) => this.send({type: 'pass', hex: message.hex, passport}))
					.catch((error: unknown) => console.warn('[kitsulan] нет пропуска для загрузки', error));
				return;
			}
			case 'list':
				for (const {meta, verified, state, reason} of message.downloads) {
					// Загрузки других серверов из той же OPFS — не наши: пропуск к ним у другой учётной записи.
					if (meta.instance !== RuntimeConfig.apiEndpoint || this.items.has(meta.hex)) continue;
					this.items.set(meta.hex, {meta, verified, state, reason, rate: 0, seenAtMs: Date.now()});
				}
				return;
		}
	}
}

/** OPFS и воркеры модулей: Chromium, Firefox, Safari 17+. */
function supported(): boolean {
	return typeof Worker === 'function' && typeof navigator.storage?.getDirectory === 'function';
}

export default new Downloads();
