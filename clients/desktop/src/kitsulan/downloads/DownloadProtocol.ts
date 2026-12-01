// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения загрузок (Р304, Р305): окно ↔ свой воркер и воркеры вкладок между собой.

/** Что знает о загрузке окно; так же она лежит в OPFS рядом с данными (`<hex>.json`). */
export interface DownloadMeta {
	readonly hex: string;
	readonly size: number;
	readonly name: string;
	/** Адрес неймспейса на узле: `{узел}/v1/ns/{неймспейс}/blob`; у публичного — `{узел}/v1/public`. */
	readonly blobUrl: string;
	/**
	 * Зеркала публичного файла (В3): `{узел}/v1/public` каждого, кроме узла инстанса. Качается со всех
	 * сразу; отказ одного — не отказ загрузки.
	 */
	readonly mirrors?: ReadonlyArray<string>;
	/** Канал — через него окно берёт у ядра пропуск; пусто — публичный файл (Р307): пропуск не нужен. */
	readonly channelId: string;
	/** Сервер (адрес API): OPFS одна на источник страницы, а пропуск даёт ядро своего сервера. */
	readonly instance: string;
	readonly createdAtMs: number;
}

export type DownloadState = 'running' | 'waiting' | 'paused' | 'done' | 'failed';

/**
 * Что лежит в OPFS рядом с данными (`<hex>.json`). `active` — загрузка должна идти: если вкладка, которая
 * её качала, закрылась, другая подхватывает её с места по карте и с этим же пропуском (Р305).
 */
export interface Stored {
	readonly meta: DownloadMeta;
	/** Карта проверенных групп по 16 КиБ, base64. */
	readonly snapshot: string;
	readonly verified: number;
	readonly state: 'active' | 'paused' | 'done' | 'failed';
	/** Почему не удалось (`not_found`, `swarm_only` и т. п.); «Продолжить» пробует снова. */
	readonly reason?: string;
	/** Пропуск в рой: им продолжает вкладка, подхватившая загрузку. */
	readonly passport: string;
}

/** Загрузка для списка окна. */
export interface Listed {
	readonly meta: DownloadMeta;
	readonly verified: number;
	readonly state: DownloadState;
	readonly reason?: string;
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
			/** Почему стоит: `no_space`, `not_found`, `passport`, `recalling` и т. п. */
			readonly reason?: string;
			/** Сведения о загрузке — когда её качает другая вкладка, а это окно о ней ещё не знает. */
			readonly meta?: DownloadMeta;
	  }
	/** Пропуск кончился — окну взять у ядра новый и прислать `pass`. */
	| {readonly type: 'need_pass'; readonly hex: string; readonly channelId: string}
	/** Загрузку удалили — здесь или в другой вкладке. */
	| {readonly type: 'removed'; readonly hex: string}
	/** Загрузки, оставшиеся в OPFS с прошлого раза или идущие в других вкладках. */
	| {readonly type: 'list'; readonly downloads: ReadonlyArray<Listed>};

/**
 * Между воркерами вкладок и фреймов учётных записей (`BroadcastChannel`, Р305). Загрузку качает тот
 * воркер, что держит её блокировку (Web Locks, `lockName`); он рассылает ход, остальные передают его своим
 * окнам. Команды окон, чей воркер загрузку не держит, уходят держащему — он отвечает ходом.
 */
export type Peer =
	| {
			readonly type: 'progress';
			readonly meta: DownloadMeta;
			readonly verified: number;
			readonly state: DownloadState;
			readonly reason?: string;
	  }
	| {readonly type: 'removed'; readonly hex: string}
	| {readonly type: 'resume'; readonly hex: string; readonly passport: string}
	| {readonly type: 'pause'; readonly hex: string}
	| {readonly type: 'forget'; readonly hex: string};

/** Каталог загрузок в OPFS. */
export const DOWNLOADS_DIR = 'kitsulan-downloads';
export const PEERS_CHANNEL = 'kitsulan-downloads';
export const dataName = (hex: string): string => `${hex}.data`;
export const metaName = (hex: string): string => `${hex}.json`;
export const lockName = (hex: string): string => `kitsulan-download:${hex}`;
