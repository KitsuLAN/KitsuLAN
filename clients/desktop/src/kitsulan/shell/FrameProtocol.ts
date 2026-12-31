// SPDX-License-Identifier: AGPL-3.0-or-later
// Словарь оболочки KitsuLAN и её окон (Ш5.3д, Р109). Оболочка — верхнее окно вкладки: колонка
// инстансов и по окну (iframe того же адреса) на аккаунт; в окне — целый Fluxer со своими
// хранилищами и своим ядром. Этот модуль общий для обеих сторон и Fluxer не импортирует (типы моста
// сочетаний — только типы, без кода).

import type {GlobalShortcutsStatus} from '@app/types/electron.d';
import type {GlobalShortcutEvent, GlobalShortcutsSyncPayload} from '@fluxer/desktop_ipc/src/DesktopBridgeTypes';

/** Версия словаря: окно и оболочка — из одной сборки, но кадр с чужой версией просто пропускается. */
const PROTOCOL = 'kitsulan.shell.v1';

/**
 * Окно Fluxer → оболочка. Прочитанное и уведомления Fluxer решает по фокусу своего окна: видимое
 * оболочка фокусирует, скрытое не отмечает прочитанным и уведомляет.
 */
export interface ReleaseHistory {
	readonly release: string;
	readonly path: string;
	readonly manifests: ReadonlyArray<string>;
}

export type ReleaseResult = 'full' | 'patch' | 'cancelled' | 'busy' | 'exists' | 'stale' | 'integrity' | 'failed';

export type FrameToShell =
	| {readonly type: 'download-release'; readonly id: string; readonly base: string; readonly hash: string;
			readonly size: number; readonly name: string; readonly update: boolean; readonly ru: boolean; readonly history?: ReleaseHistory}
	| {readonly type: 'cancel-release'; readonly id: string; readonly keepPartial?: boolean}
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
	/** Окно подписалось на сообщения оболочки: ответь `visibility` и `slots`. */
	| {readonly type: 'ready'}
	/** Открыть место из списка инстансов под домиком (Р167). */
	| {readonly type: 'activate'; readonly slotId: string}
	/** «+ Добавить инстанс» из списка под домиком: форму показывает оболочка. */
	| {readonly type: 'add-instance'}
	/** «Сменить сервер» на экране входа окна (Р330): оболочка спрашивает адрес для его места. */
	| {readonly type: 'change-instance'}
	/** Вид инстансов на ПК: колонкой или списком под домиком (Р167, Р176). */
	| {readonly type: 'presentation'; readonly presentation: Presentation}
	/** Адрес окна сменился: его вкладка — вкладка браузера, переход меняет её (Ш5.4г, Р180). */
	| {readonly type: 'route'; readonly path: string}
	/** Подписи и счётчики вкладок этого окна — для адресов из `watch-paths`. */
	| {readonly type: 'tab-info'; readonly tabs: ReadonlyArray<TabInfo>}
	/** Открыть адрес этого окна новой вкладкой: Ctrl+щелчок, средняя кнопка, пункт меню. */
	| {readonly type: 'open-tab'; readonly path: string; readonly activate: boolean}
	/** Alt+1…9 в окне: фокус почти всегда в окне, а вкладки — у оболочки. */
	| {readonly type: 'tab-key'; readonly digit: number}
	/** Окно получило фокус (щелчок в панели сплита): его вкладка — активная (Р181). */
	| {readonly type: 'focused'}
	/** Доли чатов рядом после перетаскивания ручки в окне (Р183). */
	| {readonly type: 'chat-weights'; readonly weights: ReadonlyArray<number>}
	/** Канала чата рядом больше нет (удалён канал, закрыта беседа) — убрать чат, вкладка остаётся. */
	| {readonly type: 'close-chat'; readonly path: string}
	/** «Открыть рядом» в меню канала или беседы этого окна: чатом рядом (Р184). */
	| {readonly type: 'open-beside'; readonly path: string}
	/** «В отдельное окно» в меню канала или беседы этого окна (Р187). */
	| {readonly type: 'open-popout'; readonly path: string}
	/** Отдельного окна с чатом `path` больше нет: его закрыли или канал исчез. Вкладка снова обычная (Р185). */
	| {readonly type: 'popout-closed'; readonly path: string}
	/** «Вернуть» в отдельном окне или браузер не дал его открыть: чат — снова на экране, вкладка активная. */
	| {readonly type: 'popout-restore'; readonly path: string}
	/** Ctrl+Alt+→ или ← в окне — следующий или предыдущий набор вкладок (Р194). */
	| {readonly type: 'tab-set-key'; readonly step: 1 | -1}
	/**
	 * Наборы вкладок в аккаунте окна (Р192) — JSON формата `kitsulan.tab-sets`; `null` — их там нет.
	 * Присылается при входе и при каждом изменении: с другого устройства тоже.
	 */
	| {readonly type: 'account-tab-sets'; readonly json: string | null}
	/**
	 * Сочетания для push-to-talk вне фокуса (Ш7в, Р272) — только в оболочке Tauri: привязки окна,
	 * его пауза, просьба включить хук снова и подключён ли в окне голос (PTT — окну, где голос включён
	 * последним, Р273).
	 */
	| {readonly type: 'shortcuts-sync'; readonly payload: GlobalShortcutsSyncPayload}
	| {readonly type: 'shortcuts-paused'; readonly paused: boolean}
	| {readonly type: 'shortcuts-recheck'}
	| {readonly type: 'voice'; readonly connected: boolean}
	/**
	 * Ключ доступа через системный браузер (Р315, Р331): оболочка Tauri открывает страницу `page`
	 * сервера и отвечает `passkey-result` с тем же `id`. `options` — варианты WebAuthn в JSON
	 * (`@simplewebauthn/browser`).
	 */
	| {
			readonly type: 'passkey';
			readonly id: string;
			readonly page: string;
			readonly kind: 'get' | 'create';
			readonly options: unknown;
	  }
	/** Открыть страницу церемонии `id` ещё раз или отменить её. */
	| {readonly type: 'passkey-reopen'; readonly id: string}
	| {readonly type: 'passkey-cancel'; readonly id: string}
	/** Итог замеров клиента (Р333, только профилирующая сборка): оболочка Tauri пишет его в файл. */
	| {readonly type: 'perf-report'; readonly json: string};

/** Чат рядом в окне аккаунта: адрес вкладки и доля ширины (Р183). */
export interface ChatPaneInfo {
	readonly path: string;
	readonly weight: number;
}

/** Что окно знает об адресе вкладки: подпись и счётчики. */
export interface TabInfo {
	readonly path: string;
	readonly title: string;
	/** Где: сообщество, «Личные сообщения», инстанс. */
	readonly subtitle: string | null;
	readonly iconUrl: string | null;
	readonly mentions: number;
	readonly unread: boolean;
}

/** Как показывать инстансы: колонкой слева или списком под домиком в рейле окна (Р167). */
export type Presentation = 'column' | 'list';

/** Место колонки для списка в окне — без адресов и ключей аккаунтов. */
export interface SlotSummary {
	readonly id: string;
	readonly instanceName: string | null;
	readonly userName: string | null;
	readonly iconUrl: string | null;
	readonly mentions: number;
	readonly unread: boolean;
}

/** Оболочка → окно Fluxer. */
export type ShellToFrame =
	| {readonly type: 'release-running'; readonly id: string; readonly running: boolean}
	| {readonly type: 'release-progress'; readonly id: string; readonly done: number}
	| {readonly type: 'release-result'; readonly id: string; readonly result: ReleaseResult}
	/** Повторный щелчок по выбранному значку колонки — главная инстанса (Р110). */
	| {readonly type: 'open-home'}
	/**
	 * Видно ли окно: при смене выбранного — всем окнам, на `ready` — спросившему. Скрытое окно
	 * работает дальше, но выгружает тяжёлое чужое — встроенные страницы главной (Ш5.4б, Р64).
	 */
	| {readonly type: 'visibility'; readonly visible: boolean}
	/**
	 * Места колонки и вид — при каждом изменении и в ответ на `ready`. `listMode` — колонки нет (вид
	 * «список» или узкий экран), и окно показывает стрелку списка под домиком.
	 */
	| {
			readonly type: 'slots';
			readonly slots: ReadonlyArray<SlotSummary>;
			readonly activeId: string;
			readonly presentation: Presentation;
			readonly listMode: boolean;
	  }
	/** Перейти на адрес выбранной вкладки (Ш5.4г). */
	| {readonly type: 'navigate'; readonly path: string}
	/** Адреса вкладок этого окна: на них окно отвечает `tab-info` и обновляет его при изменениях. */
	| {readonly type: 'watch-paths'; readonly paths: ReadonlyArray<string>}
	/**
	 * Чаты рядом в окне (Р183): пусто — один чат. Чат в фокусе — адрес окна; щелчок в соседний чат
	 * окно делает переходом на его адрес.
	 */
	| {readonly type: 'chats'; readonly panes: ReadonlyArray<ChatPaneInfo>}
	/**
	 * Чат этого окна в отдельном окне (Р185): `null` — такого нет. Окно открывает его само — браузер
	 * даёт это сделать в первые секунды после щелчка и окнам того же источника, что оболочка.
	 */
	| {readonly type: 'popout'; readonly path: string | null}
	/** Поднять отдельное окно: щелчок по его вкладке или Alt+цифра. */
	| {readonly type: 'popout-raise'}
	/** Сохранить наборы вкладок в аккаунт окна (Р192): JSON формата `kitsulan.tab-sets`. */
	| {readonly type: 'store-tab-sets'; readonly json: string}
	/** Сочетание этого окна нажато или отпущено (Ш7в) — только переход, без сырых клавиш (Р271). */
	| {readonly type: 'shortcut'; readonly event: GlobalShortcutEvent}
	/** Статус хука ввода — при изменении и в ответ на `ready`. */
	| {readonly type: 'shortcuts-status'; readonly status: GlobalShortcutsStatus}
	/** Чем кончилась церемония ключа `id` (Р331): ответ ключа в JSON или код ошибки моста. */
	| {readonly type: 'passkey-result'; readonly id: string; readonly response: unknown; readonly error: string | null};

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
	/** Оболочка — приложение Tauri: сочетания вне фокуса окно получает через неё (Ш7в, Р272). */
	readonly nativeShortcuts?: boolean;
	readonly nativeReleases?: boolean;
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
			nativeShortcuts: parsed.nativeShortcuts === true,
			...(parsed.nativeReleases === true && {nativeReleases: true}),
		};
	} catch {
		return null;
	}
}

/** Alt+1…9 без других модификаторов — выбрать вкладку (Ш5.4г, как в larperCord и браузерах). */
export function tabDigit(event: Pick<KeyboardEvent, 'altKey' | 'ctrlKey' | 'metaKey' | 'shiftKey' | 'code'>): number | null {
	if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null;
	const match = /^Digit([1-9])$/.exec(event.code);
	return match === null ? null : Number(match[1]);
}

/** Ctrl+Alt+→ и ← без других модификаторов — следующий и предыдущий набор вкладок (Р194). */
export function tabSetStep(event: Pick<KeyboardEvent, 'altKey' | 'ctrlKey' | 'metaKey' | 'shiftKey' | 'key'>): 1 | -1 | null {
	if (!event.altKey || !event.ctrlKey || event.metaKey || event.shiftKey) return null;
	if (event.key === 'ArrowRight') return 1;
	if (event.key === 'ArrowLeft') return -1;
	return null;
}

/** Верхнее окно вкладки — оболочка; окно внутри неё — Fluxer. */
export function isShellWindow(): boolean {
	return window.self === window.top;
}
