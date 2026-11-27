// SPDX-License-Identifier: AGPL-3.0-or-later
// Словарь оболочки KitsuLAN и её окон (Ш5.3д, Р109). Оболочка — верхнее окно вкладки: колонка
// инстансов и по окну (iframe того же адреса) на аккаунт; в окне — целый Fluxer со своими
// хранилищами и своим ядром. Этот модуль общий для обеих сторон и Fluxer не импортирует.

/** Версия словаря: окно и оболочка — из одной сборки, но кадр с чужой версией просто пропускается. */
const PROTOCOL = 'kitsulan.shell.v1';

/**
 * Окно Fluxer → оболочка. Прочитанное и уведомления Fluxer решает по фокусу своего окна: видимое
 * оболочка фокусирует, скрытое не отмечает прочитанным и уведомляет.
 */
export type FrameToShell =
	/** Кто вошёл в окне: аккаунт и инстанс (имя, значок) — для значка в колонке и для перезапуска. */
	| {
			readonly type: 'identity';
			readonly accountKey: string;
			readonly instanceUrl: string;
			readonly instanceName: string;
			readonly iconUrl: string | null;
			readonly userName: string;
	  }
	/** В окне никто не вошёл: вход, регистрация или выход из аккаунта. */
	| {readonly type: 'signed-out'}
	/** Счётчики для значка: упоминания и есть ли непрочитанное (Ш5.3д, часть 2). */
	| {readonly type: 'counters'; readonly mentions: number; readonly unread: boolean}
	/** Сделать окно видимым: щелчок по уведомлению, переход по ссылке. */
	| {readonly type: 'show'}
	/** Перейти к соседнему инстансу колонки (сочетания клавиш Fluxer «следующий аккаунт»). */
	| {readonly type: 'cycle'; readonly step: 1 | -1}
	/** Окно подписалось на сообщения оболочки: ответь `visibility`. */
	| {readonly type: 'ready'};

/** Оболочка → окно Fluxer. */
export type ShellToFrame =
	/** Повторный щелчок по выбранному значку колонки — главная инстанса (Р110). */
	| {readonly type: 'open-home'}
	/**
	 * Видно ли окно: при смене выбранного — всем окнам, на `ready` — спросившему. Скрытое окно
	 * работает дальше, но выгружает тяжёлое чужое — встроенные страницы главной (Ш5.4б, Р64).
	 */
	| {readonly type: 'visibility'; readonly visible: boolean};

interface Envelope<T> {
	readonly protocol: typeof PROTOCOL;
	readonly message: T;
}

export function envelope<T>(message: T): Envelope<T> {
	return {protocol: PROTOCOL, message};
}

/** Сообщение словаря или `null`, если кадр чужой (расширения, LiveKit, отладчики). */
export function unwrap<T>(data: unknown): T | null {
	if (typeof data !== 'object' || data === null) return null;
	const candidate = data as Partial<Envelope<T>>;
	return candidate.protocol === PROTOCOL && candidate.message !== undefined ? candidate.message : null;
}

/**
 * Привязка окна: оболочка задаёт её через `name` iframe, Fluxer читает `window.name` до запуска.
 * Имя окна переживает переходы внутри него и перезагрузку окна, а адресов Fluxer не трогает.
 */
export interface FrameBinding {
	/** Место окна в колонке; живёт, пока окно не убрали из колонки. */
	readonly slotId: string;
	/** Аккаунт, который окно поднимает при запуске; `null` — окно для входа в новый инстанс. */
	readonly accountKey: string | null;
	/**
	 * Инстанс окна без аккаунта: Fluxer в нём ведёт себя так, будто страницу отдал этот инстанс, —
	 * вход, регистрация или мастер настройки чистого инстанса. `null` — инстанс адреса страницы.
	 */
	readonly instanceUrl: string | null;
}

const NAME_PREFIX = 'kitsulan-frame:';

export function frameName(binding: FrameBinding): string {
	return NAME_PREFIX + JSON.stringify(binding);
}

/** Привязка этого окна или `null`, если Fluxer запущен не в окне оболочки. */
export function readFrameBinding(name: string): FrameBinding | null {
	if (!name.startsWith(NAME_PREFIX)) return null;
	try {
		const parsed = JSON.parse(name.slice(NAME_PREFIX.length)) as Partial<FrameBinding>;
		if (typeof parsed.slotId !== 'string' || parsed.slotId === '') return null;
		return {
			slotId: parsed.slotId,
			accountKey: typeof parsed.accountKey === 'string' ? parsed.accountKey : null,
			instanceUrl: typeof parsed.instanceUrl === 'string' ? parsed.instanceUrl : null,
		};
	} catch {
		return null;
	}
}

/** Верхнее окно вкладки — оболочка; окно внутри неё — Fluxer. */
export function isShellWindow(): boolean {
	return window.self === window.top;
}
