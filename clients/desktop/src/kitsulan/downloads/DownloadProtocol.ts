// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения между окном и воркером загрузок (Р304).

/** Что знает о загрузке окно; так же она лежит в OPFS рядом с данными (`<hex>.json`). */
export interface DownloadMeta {
	readonly hex: string;
	readonly size: number;
	readonly name: string;
	/** Адрес неймспейса на узле: `{узел}/v1/ns/{неймспейс}/blob`. */
	readonly blobUrl: string;
	/** Канал — через него окно берёт у ядра пропуск. */
	readonly channelId: string;
	/** Сервер (адрес API): OPFS одна на источник страницы, а пропуск даёт ядро своего сервера. */
	readonly instance: string;
	readonly createdAtMs: number;
}

export type DownloadState = 'running' | 'waiting' | 'paused' | 'done' | 'failed';

/** Что лежит в OPFS рядом с данными (`<hex>.json`): по карте загрузка продолжается после перезагрузки. */
export interface Stored {
	readonly meta: DownloadMeta;
	/** Карта проверенных групп по 16 КиБ, base64. */
	readonly snapshot: string;
	readonly verified: number;
	readonly done: boolean;
}

export type ToWorker =
	| {readonly type: 'start'; readonly meta: DownloadMeta; readonly passport: string}
	| {readonly type: 'pass'; readonly hex: string; readonly passport: string}
	| {readonly type: 'pause'; readonly hex: string}
	| {readonly type: 'forget'; readonly hex: string}
	| {readonly type: 'list'};

export type FromWorker =
	| {
			readonly type: 'progress';
			readonly hex: string;
			readonly verified: number;
			readonly state: DownloadState;
			/** Почему стоит: `no_space`, `refused`, `gave_up`, `passport` и т. п. */
			readonly reason?: string;
	  }
	/** Пропуск кончился — окну взять у ядра новый и прислать `pass`. */
	| {readonly type: 'need_pass'; readonly hex: string; readonly channelId: string}
	/** Загрузки, оставшиеся в OPFS с прошлого раза. */
	| {
			readonly type: 'list';
			readonly downloads: ReadonlyArray<{
				readonly meta: DownloadMeta;
				readonly verified: number;
				readonly done: boolean;
			}>;
	  };

/** Каталог загрузок в OPFS. */
export const DOWNLOADS_DIR = 'kitsulan-downloads';
export const dataName = (hex: string): string => `${hex}.data`;
export const metaName = (hex: string): string => `${hex}.json`;
