// SPDX-License-Identifier: AGPL-3.0-or-later
// Вкладки «Мастерской» (Ш5.4г, Р180): одна полоса на все инстансы, вкладка — место колонки (окно
// аккаунта) и адрес в нём. Вкладка ведёт себя как вкладка браузера: переход внутри окна меняет её
// адрес, новая открывается явно. Окно у аккаунта одно (Р109), поэтому у каждого места есть «своя»
// вкладка — та, чей адрес окно сейчас показывает; переход на другую вкладку того же места ведёт окно
// на её адрес. Модуль без React и DOM: те же правила потом повторит GPUI.
//
// Сплит (Р181): до трёх панелей в ряд, в каждой — окно своего аккаунта (аккаунт живёт в одной панели,
// Р164). Панель в фокусе — место активной вкладки; вкладка аккаунта, которого нет на экране, встаёт в
// панель в фокусе. Ширины — долями (`weight`), пиксели решает отрисовщик.
//
// Чаты рядом внутри окна аккаунта (Р183): до двух вкладок одного аккаунта рядом. Чат в фокусе —
// вкладка, чей адрес окно показывает (`frameTabs`); один адрес — в одном чате.
//
// Чат в отдельном окне (Р185–Р188): одна вкладка на всю оболочку (`detached`). Она остаётся в полосе,
// но не на экране: не активная, не своя вкладка окна, не чат рядом. Отдельное окно открывает и держит
// окно аккаунта; после перезагрузки его нет — вкладка снова обычная.

/** Подпись вкладки — её присылает окно: оно знает каналы, сообщества и собеседников. */
export interface TabLabel {
	readonly title: string;
	/** Где: сообщество, «Личные сообщения», инстанс. */
	readonly subtitle: string | null;
	readonly iconUrl: string | null;
}

export interface Tab {
	readonly id: string;
	/** Место колонки — окно аккаунта. */
	readonly slotId: string;
	/** Адрес внутри окна (`/channels/…`, `/home`). */
	readonly path: string;
	/** `null` — окно ещё не прислало подпись. */
	readonly label: TabLabel | null;
}

/** Панель сплита: окно места и доля ширины. */
export interface Pane {
	readonly slotId: string;
	readonly weight: number;
}

/** Чат рядом в окне аккаунта: вкладка этого аккаунта и доля ширины. */
export interface Chat {
	readonly tabId: string;
	readonly weight: number;
}

export interface Workspace {
	readonly tabs: ReadonlyArray<Tab>;
	readonly activeTabId: string | null;
	/** Место → вкладка, чей адрес окно места сейчас показывает. */
	readonly frameTabs: Readonly<Record<string, string>>;
	/** Недавние вкладки, первая — самая свежая: кого показать при выборе места. */
	readonly recent: ReadonlyArray<string>;
	/** Панели сплита слева направо; пусто — одна панель, место активной вкладки. */
	readonly panes: ReadonlyArray<Pane>;
	/** Место → чаты рядом слева направо; нет — в окне один чат, своя вкладка места. */
	readonly chats: Readonly<Record<string, ReadonlyArray<Chat>>>;
	/** Вкладка, чей чат — в отдельном окне; `null` — такого окна нет. */
	readonly detached: string | null;
}

export const MAX_PANES = 3;
export const MAX_CHATS = 2;

export const EMPTY_WORKSPACE: Workspace = {
	tabs: [],
	activeTabId: null,
	frameTabs: {},
	recent: [],
	panes: [],
	chats: {},
	detached: null,
};

/**
 * Адрес канала без сообщения: `/channels/<где>/<канал>/<сообщение>` → `/channels/<где>/<канал>`.
 * Вкладки сравниваются по нему — один канал в одной вкладке, переход к сообщению — та же вкладка.
 */
export function channelKey(path: string): string {
	const parts = path.split('/');
	return parts[1] === 'channels' && parts.length > 4 ? parts.slice(0, 4).join('/') : path;
}

export function activeTab(workspace: Workspace): Tab | null {
	return workspace.tabs.find((tab) => tab.id === workspace.activeTabId) ?? null;
}

function tabById(workspace: Workspace, id: string): Tab | null {
	return workspace.tabs.find((tab) => tab.id === id) ?? null;
}

function withoutKey<T>(record: Readonly<Record<string, T>>, key: string): Record<string, T> {
	const next = {...record};
	delete next[key];
	return next;
}

/**
 * Сделать вкладку активной: её окно показывает её адрес, она — самая свежая. При сплите её место
 * получает фокус; места нет на экране — оно встаёт вместо места в фокусе. Вынесенную в отдельное окно
 * — нет: её окно поднимает оболочка (Р185).
 */
export function activateTab(workspace: Workspace, id: string): Workspace {
	const tab = tabById(workspace, id);
	if (tab === null || id === workspace.detached) return workspace;
	let panes = workspace.panes;
	if (panes.length > 0 && !panes.some((pane) => pane.slotId === tab.slotId)) {
		const focused = activeTab(workspace)?.slotId;
		const at = panes.findIndex((pane) => pane.slotId === focused);
		const replaced = at < 0 ? panes.length - 1 : at;
		panes = panes.map((pane, index) => (index === replaced ? {...pane, slotId: tab.slotId} : pane));
	}
	return {
		...focusChat(workspace, tab.slotId, id),
		activeTabId: id,
		recent: [id, ...workspace.recent.filter((other) => other !== id)],
		panes,
	};
}

/**
 * Окно места показывает вкладку `tabId`: она — чат в фокусе. При чатах рядом вкладка не на экране
 * встаёт вместо чата в фокусе.
 */
function focusChat(workspace: Workspace, slotId: string, tabId: string): Workspace {
	const chats = workspace.chats[slotId];
	let next = workspace.chats;
	if (chats !== undefined && !chats.some((chat) => chat.tabId === tabId)) {
		const at = chats.findIndex((chat) => chat.tabId === workspace.frameTabs[slotId]);
		const replaced = at < 0 ? chats.length - 1 : at;
		next = {...next, [slotId]: chats.map((chat, index) => (index === replaced ? {...chat, tabId} : chat))};
	}
	return {...workspace, chats: next, frameTabs: {...workspace.frameTabs, [slotId]: tabId}};
}

/** Вкладки на экране в окне места слева направо: чаты рядом или одна своя вкладка. */
export function displayedChats(workspace: Workspace, slotId: string): Array<Tab> {
	const chats = workspace.chats[slotId];
	if (chats !== undefined) return chats.flatMap((chat) => tabById(workspace, chat.tabId) ?? []);
	const own = workspace.frameTabs[slotId];
	const tab = own === undefined ? null : tabById(workspace, own);
	return tab === null ? [] : [tab];
}

/** Места на экране слева направо: панели сплита или одно место активной вкладки. */
export function displayedSlots(workspace: Workspace): Array<string> {
	if (workspace.panes.length > 0) return workspace.panes.map((pane) => pane.slotId);
	const tab = activeTab(workspace);
	return tab === null ? [] : [tab.slotId];
}

/** Убрать панель места; останется одна — сплита нет. */
function withoutPane(panes: ReadonlyArray<Pane>, slotId: string): ReadonlyArray<Pane> {
	const rest = panes.filter((pane) => pane.slotId !== slotId);
	return rest.length <= 1 ? [] : rest;
}

/** Соседняя панель места: слева, нет — справа. */
function neighbourPane(panes: ReadonlyArray<Pane>, slotId: string): string | null {
	const at = panes.findIndex((pane) => pane.slotId === slotId);
	if (at < 0) return null;
	return panes[at - 1]?.slotId ?? panes[at + 1]?.slotId ?? null;
}

export interface OpenTab {
	readonly id: string;
	readonly slotId: string;
	readonly path: string;
	readonly label?: TabLabel | null;
	/** Сразу показать; иначе — в фоне, как средней кнопкой в браузере. */
	readonly activate: boolean;
}

/**
 * Новая вкладка — справа от активной. Такая же (место и адрес) уже открыта — она и показывается,
 * второй не будет: два ярлыка одного канала только путали бы.
 */
export function openTab(workspace: Workspace, open: OpenTab): Workspace {
	const existing = workspace.tabs.find(
		(tab) => tab.slotId === open.slotId && channelKey(tab.path) === channelKey(open.path),
	);
	if (existing !== undefined) return open.activate ? activateTab(workspace, existing.id) : workspace;
	const tab: Tab = {id: open.id, slotId: open.slotId, path: open.path, label: open.label ?? null};
	const activeIndex = workspace.tabs.findIndex((other) => other.id === workspace.activeTabId);
	const tabs = [...workspace.tabs];
	tabs.splice(activeIndex < 0 ? tabs.length : activeIndex + 1, 0, tab);
	const next: Workspace = {
		...workspace,
		tabs,
		recent: [...workspace.recent, tab.id],
		// У места ещё нет своей вкладки — окно показывает адрес этой.
		frameTabs: open.slotId in workspace.frameTabs ? workspace.frameTabs : {...workspace.frameTabs, [open.slotId]: tab.id},
	};
	return open.activate || next.activeTabId === null ? activateTab(next, tab.id) : next;
}

/**
 * Закрыть вкладку. Последнюю не закрыть: окну всегда есть что показать. Вместо активной — соседняя
 * справа, нет её — слева, как в браузере. Закрыли последнюю на экране — возвращается вынесенная.
 */
export function closeTab(workspace: Workspace, id: string): Workspace {
	if (!workspace.tabs.some((tab) => tab.id === id) || workspace.tabs.length === 1) return workspace;
	const tabs = workspace.tabs.filter((tab) => tab.id !== id);
	// Вынесенная не на экране: закрыть её — закрыть и отдельное окно.
	if (workspace.detached === id) return {...workspace, tabs, detached: null};
	const shown = tabs.filter((tab) => tab.id !== workspace.detached);
	if (shown.length === 0) return {...leaveScreen(undetach(workspace), id, tabs), tabs};
	return {...leaveScreen(workspace, id, shown), tabs};
}

/**
 * Вкладка уходит с экрана — её закрыли или вынесли в отдельное окно: чат рядом, окно места, панель
 * и фокус обходятся без неё. `shown` — вкладки, которые можно показывать дальше (без неё). Список
 * вкладок не меняется.
 */
function leaveScreen(workspace: Workspace, id: string, shown: ReadonlyArray<Tab>): Workspace {
	const index = workspace.tabs.findIndex((tab) => tab.id === id);
	const leaving = workspace.tabs[index];
	const recent = workspace.recent.filter((other) => other !== id);
	// Вкладка была чатом рядом — уходит и чат; второй чат остаётся в окне один.
	const slotChats = workspace.chats[leaving.slotId];
	const otherChat = slotChats?.some((chat) => chat.tabId === id)
		? slotChats.find((chat) => chat.tabId !== id)?.tabId
		: undefined;
	const chats = otherChat === undefined ? workspace.chats : withoutChat(workspace.chats, leaving.slotId, id);
	let frameTabs: Record<string, string> = {...workspace.frameTabs};
	if (frameTabs[leaving.slotId] === id) {
		const fallback =
			otherChat ?? recent.find((other) => shown.some((tab) => tab.id === other && tab.slotId === leaving.slotId));
		frameTabs = fallback === undefined ? withoutKey(frameTabs, leaving.slotId) : {...frameTabs, [leaving.slotId]: fallback};
	}
	// Последняя вкладка места на экране в сплите — уходит и его панель: окну нечего показывать.
	const slotEmptied = !shown.some((tab) => tab.slotId === leaving.slotId);
	const neighbourSlot = slotEmptied ? neighbourPane(workspace.panes, leaving.slotId) : null;
	const panes = slotEmptied ? withoutPane(workspace.panes, leaving.slotId) : workspace.panes;
	const next: Workspace = {...workspace, recent, frameTabs, panes, chats};
	if (workspace.activeTabId !== id) return next;
	// Фокус остаётся в окне: второй чат рядом.
	if (otherChat !== undefined) return activateTab({...next, activeTabId: null}, otherChat);
	// При сплите фокус остаётся в панели: своя следующая вкладка места или соседняя панель.
	const inPane = workspace.panes.some((pane) => pane.slotId === leaving.slotId);
	const paneSlot = !inPane ? null : slotEmptied ? neighbourSlot : leaving.slotId;
	const paneTab = paneSlot === null ? undefined : frameTabs[paneSlot];
	const showable = new Set(shown.map((tab) => tab.id));
	const right = workspace.tabs.slice(index + 1).find((tab) => showable.has(tab.id));
	const left = workspace.tabs.slice(0, index).findLast((tab) => showable.has(tab.id));
	const neighbour = paneTab ?? right?.id ?? left?.id;
	return neighbour === undefined ? {...next, activeTabId: null} : activateTab({...next, activeTabId: null}, neighbour);
}

/** Чат вкладки можно вынести в отдельное окно: это канал или беседа (Р187). */
export function canDetach(tab: Tab): boolean {
	const [, root, , channelId] = tab.path.split('/');
	return root === 'channels' && channelId !== undefined && channelId !== '';
}

/**
 * Вынести чат вкладки в отдельное окно (Р185, Р186): вкладка остаётся в полосе, а с экрана уходит.
 * Окно одно: вынесенная прежде вкладка — снова обычная. Показать без неё нечего — не выносится.
 */
export function detachTab(workspace: Workspace, id: string): Workspace {
	const tab = tabById(workspace, id);
	if (tab === null || !canDetach(tab) || workspace.detached === id) return workspace;
	const shown = workspace.tabs.filter((other) => other.id !== id);
	if (shown.length === 0) return workspace;
	return {...leaveScreen(undetach(workspace), id, shown), detached: id};
}

/** Вынесенная вкладка — снова обычная: на экран может встать, в недавних — последней. */
function undetach(workspace: Workspace): Workspace {
	if (workspace.detached === null) return workspace;
	return {...workspace, detached: null, recent: [...workspace.recent, workspace.detached]};
}

/** «Вернуть» в отдельном окне: чат — снова на экране, его вкладка активная. */
export function attachDetached(workspace: Workspace): Workspace {
	if (workspace.detached === null) return workspace;
	return activateTab(undetach(workspace), workspace.detached);
}

/** Отдельное окно закрыли: вкладка снова обычная, на экран не встаёт (Р185). */
export function detachedClosed(workspace: Workspace): Workspace {
	return undetach(workspace);
}

/** Переставить вкладку на место `index` (перетаскивание). */
export function moveTab(workspace: Workspace, id: string, index: number): Workspace {
	const from = workspace.tabs.findIndex((tab) => tab.id === id);
	if (from < 0) return workspace;
	const tabs = [...workspace.tabs];
	const [tab] = tabs.splice(from, 1);
	tabs.splice(Math.max(0, Math.min(index, tabs.length)), 0, tab);
	return {...workspace, tabs};
}

/**
 * Окно места перешло на `path` (человек щёлкнул канал, Fluxer перенаправил): адрес меняет своя
 * вкладка места. Своей нет — ничего: окно без вкладки скрыто, а вкладку ему откроет показ места
 * (`showSlot`) — щелчок в колонке, уведомление, ссылка.
 */
export function frameNavigated(workspace: Workspace, slotId: string, path: string): Workspace {
	const ownId = workspace.frameTabs[slotId];
	const own = ownId === undefined ? null : tabById(workspace, ownId);
	if (own === null) return workspace;
	if (own.path === path) return workspace;
	// Этот канал уже открыт другой вкладкой этого места — окно теперь показывает её (с новым адресом,
	// например сообщения), а своя вкладка остаётся на прежнем: ярлык не пропадает и не прыгает.
	const twin = workspace.tabs.find(
		(tab) => tab.slotId === slotId && channelKey(tab.path) === channelKey(path) && tab.id !== own.id,
	);
	if (twin !== undefined && channelKey(own.path) !== channelKey(path)) {
		// Канал вынесенного чата открыли в окне аккаунта (быстрый переход, ссылка) — чат возвращается.
		const base = twin.id === workspace.detached ? undetach(workspace) : workspace;
		const moved = twin.path === path ? base : withPath(base, twin.id, path);
		if (workspace.activeTabId === own.id) return activateTab(moved, twin.id);
		return focusChat(moved, slotId, twin.id);
	}
	// Тот же канал (переход к сообщению) — подпись прежняя.
	if (channelKey(own.path) === channelKey(path)) return withPath(workspace, own.id, path, own.label);
	return withPath(workspace, own.id, path);
}

function withPath(workspace: Workspace, tabId: string, path: string, label: TabLabel | null = null): Workspace {
	return {...workspace, tabs: workspace.tabs.map((tab) => (tab.id === tabId ? {...tab, path, label} : tab))};
}

/**
 * Человек выбрал место в колонке (или окно попросило показать себя): показать вкладку, которую окно
 * места сейчас показывает, иначе самую свежую его вкладку, иначе открыть вкладку на `path` — где
 * окно сейчас.
 */
export function showSlot(workspace: Workspace, slotId: string, path: string, newId: string): Workspace {
	const current = activeTab(workspace);
	if (current?.slotId === slotId) return workspace;
	const ownId = workspace.frameTabs[slotId];
	if (ownId !== undefined && tabById(workspace, ownId) !== null) return activateTab(workspace, ownId);
	const recentId = workspace.recent.find((id) => tabById(workspace, id)?.slotId === slotId);
	if (recentId !== undefined) return activateTab(workspace, recentId);
	// У места одна вкладка, и та вынесена — она и возвращается на экран.
	const detached = workspace.detached === null ? null : tabById(workspace, workspace.detached);
	if (detached?.slotId === slotId) return attachDetached(workspace);
	return openTab(workspace, {id: newId, slotId, path, activate: true});
}

/** Место убрали из колонки — его вкладки и панель уходят. */
export function removeSlot(workspace: Workspace, slotId: string): Workspace {
	const tabs = workspace.tabs.filter((tab) => tab.slotId !== slotId);
	const recent = workspace.recent.filter((id) => tabs.some((tab) => tab.id === id));
	const neighbourSlot = neighbourPane(workspace.panes, slotId);
	const frameTabs = withoutKey(workspace.frameTabs, slotId);
	const next: Workspace = {
		...workspace,
		tabs,
		recent,
		frameTabs,
		panes: withoutPane(workspace.panes, slotId),
		chats: withoutKey(workspace.chats, slotId),
		detached: tabs.some((tab) => tab.id === workspace.detached) ? workspace.detached : null,
	};
	if (tabs.some((tab) => tab.id === workspace.activeTabId)) return next;
	const fallback = (neighbourSlot === null ? undefined : frameTabs[neighbourSlot]) ?? recent[0] ?? tabs[0]?.id;
	return fallback === undefined ? {...next, activeTabId: null} : activateTab({...next, activeTabId: null}, fallback);
}

/**
 * «Открыть рядом» (Р181, Р183): место вкладки — новой панелью справа (или слева) от панели в фокусе,
 * фокус — ей. Место уже на экране — просто фокус. Вкладка того же аккаунта, что в фокусе, — чатом
 * рядом внутри его окна. Панелей уже три (чатов — два) — заменяется крайняя справа не в фокусе.
 */
export function openBeside(workspace: Workspace, tabId: string, side: 'left' | 'right' = 'right'): Workspace {
	// Вынесенная в отдельное окно — возвращается рядом.
	if (tabId === workspace.detached) workspace = undetach(workspace);
	const tab = tabById(workspace, tabId);
	const focused = activeTab(workspace);
	if (tab === null || focused === null || tab.id === focused.id) return workspace;
	if (tab.slotId === focused.slotId) return openChatBeside(workspace, tab, focused, side);
	if (workspace.panes.some((pane) => pane.slotId === tab.slotId)) return activateTab(workspace, tabId);
	const panes = workspace.panes.length > 0 ? [...workspace.panes] : [{slotId: focused.slotId, weight: 1}];
	const weight = panes.reduce((sum, pane) => sum + pane.weight, 0) / panes.length;
	if (panes.length >= MAX_PANES) {
		// Крайняя справа панель не в фокусе: в фокусе всегда одна, так что такая есть.
		const index = panes.findLastIndex((pane) => pane.slotId !== focused.slotId);
		panes[index] = {slotId: tab.slotId, weight: panes[index].weight};
	} else {
		const at = panes.findIndex((pane) => pane.slotId === focused.slotId);
		panes.splice(side === 'right' ? at + 1 : at, 0, {slotId: tab.slotId, weight});
	}
	return activateTab({...workspace, panes}, tabId);
}

function openChatBeside(workspace: Workspace, tab: Tab, focused: Tab, side: 'left' | 'right'): Workspace {
	const current = workspace.chats[tab.slotId];
	if (current?.some((chat) => chat.tabId === tab.id)) return activateTab(workspace, tab.id);
	const chats = current !== undefined ? [...current] : [{tabId: focused.id, weight: 1}];
	if (chats.length >= MAX_CHATS) {
		const index = chats.findLastIndex((chat) => chat.tabId !== focused.id);
		chats[index] = {tabId: tab.id, weight: chats[index].weight};
	} else {
		const weight = chats.reduce((sum, chat) => sum + chat.weight, 0) / chats.length;
		const at = chats.findIndex((chat) => chat.tabId === focused.id);
		chats.splice(side === 'right' ? at + 1 : at, 0, {tabId: tab.id, weight});
	}
	return activateTab({...workspace, chats: {...workspace.chats, [tab.slotId]: chats}}, tab.id);
}

/** Убрать чат вкладки; останется один — чатов рядом нет. */
function withoutChat(
	all: Readonly<Record<string, ReadonlyArray<Chat>>>,
	slotId: string,
	tabId: string,
): Readonly<Record<string, ReadonlyArray<Chat>>> {
	const rest = (all[slotId] ?? []).filter((chat) => chat.tabId !== tabId);
	return rest.length <= 1 ? withoutKey(all, slotId) : {...all, [slotId]: rest};
}

/** Закрыть чат рядом (вкладка остаётся); фокус — второму чату. */
export function closeChat(workspace: Workspace, slotId: string, tabId: string): Workspace {
	const chats = workspace.chats[slotId];
	if (!chats?.some((chat) => chat.tabId === tabId)) return workspace;
	const other = chats.find((chat) => chat.tabId !== tabId)?.tabId;
	const next: Workspace = {...workspace, chats: withoutChat(workspace.chats, slotId, tabId)};
	if (other === undefined || workspace.frameTabs[slotId] !== tabId) return next;
	if (workspace.activeTabId === tabId) return activateTab({...next, activeTabId: null}, other);
	return {...next, frameTabs: {...next.frameTabs, [slotId]: other}};
}

/** Доли чатов места после перетаскивания ручки. */
export function setChatWeights(workspace: Workspace, slotId: string, weights: ReadonlyArray<number>): Workspace {
	const chats = workspace.chats[slotId];
	if (chats === undefined || weights.length !== chats.length || weights.some((weight) => !(weight > 0))) {
		return workspace;
	}
	return {
		...workspace,
		chats: {...workspace.chats, [slotId]: chats.map((chat, index) => ({...chat, weight: weights[index]}))},
	};
}

/** Закрыть панель места (вкладки остаются); фокус — соседней панели. */
export function closePane(workspace: Workspace, slotId: string): Workspace {
	if (!workspace.panes.some((pane) => pane.slotId === slotId)) return workspace;
	const neighbourSlot = neighbourPane(workspace.panes, slotId);
	const next: Workspace = {...workspace, panes: withoutPane(workspace.panes, slotId)};
	if (activeTab(workspace)?.slotId !== slotId || neighbourSlot === null) return next;
	const tabId = workspace.frameTabs[neighbourSlot];
	return tabId === undefined ? next : activateTab({...next, activeTabId: null}, tabId);
}

/** Доли панелей после перетаскивания ручки; длина — как у панелей, доли — больше нуля. */
export function setPaneWeights(workspace: Workspace, weights: ReadonlyArray<number>): Workspace {
	if (weights.length !== workspace.panes.length || weights.some((weight) => !(weight > 0))) return workspace;
	return {...workspace, panes: workspace.panes.map((pane, index) => ({...pane, weight: weights[index]}))};
}

/** Окно места получило фокус (щелчок в панели): его вкладка — активная. */
export function focusSlot(workspace: Workspace, slotId: string): Workspace {
	if (activeTab(workspace)?.slotId === slotId || !workspace.panes.some((pane) => pane.slotId === slotId)) {
		return workspace;
	}
	const tabId = workspace.frameTabs[slotId];
	return tabId === undefined ? workspace : activateTab(workspace, tabId);
}

/** Подпись пришла от окна места — всем его вкладкам с этим адресом. */
export function setLabel(workspace: Workspace, slotId: string, path: string, label: TabLabel): Workspace {
	let changed = false;
	const tabs = workspace.tabs.map((tab) => {
		if (tab.slotId !== slotId || tab.path !== path || sameLabel(tab.label, label)) return tab;
		changed = true;
		return {...tab, label};
	});
	return changed ? {...workspace, tabs} : workspace;
}

function sameLabel(a: TabLabel | null, b: TabLabel): boolean {
	return a !== null && a.title === b.title && a.subtitle === b.subtitle && a.iconUrl === b.iconUrl;
}

/** Alt+1…8 — вкладка по порядку, Alt+9 — последняя, как в браузере. */
export function tabForDigit(workspace: Workspace, digit: number): Tab | null {
	if (digit < 1 || digit > 9 || workspace.tabs.length === 0) return null;
	if (digit === 9) return workspace.tabs[workspace.tabs.length - 1];
	return workspace.tabs[digit - 1] ?? null;
}

/** Адреса вкладок места — окно присылает для них подписи. */
export function slotPaths(workspace: Workspace, slotId: string): Array<string> {
	return [...new Set(workspace.tabs.filter((tab) => tab.slotId === slotId).map((tab) => tab.path))];
}

/**
 * Сохранённое состояние, проверенное: из хранилища может прийти что угодно (другая версия, правка
 * руками). Вкладки чужих мест (их убрали из колонки) отбрасываются.
 */
export function restoreWorkspace(raw: unknown, slotIds: ReadonlySet<string>): Workspace {
	if (typeof raw !== 'object' || raw === null) return EMPTY_WORKSPACE;
	const stored = raw as Partial<Record<keyof Workspace, unknown>>;
	const tabs = Array.isArray(stored.tabs) ? stored.tabs.flatMap((tab) => restoreTab(tab, slotIds)) : [];
	const ids = new Set(tabs.map((tab) => tab.id));
	const recent = Array.isArray(stored.recent)
		? stored.recent.filter((id): id is string => typeof id === 'string' && ids.has(id))
		: [];
	const frameTabs: Record<string, string> = {};
	if (typeof stored.frameTabs === 'object' && stored.frameTabs !== null) {
		for (const [slotId, tabId] of Object.entries(stored.frameTabs)) {
			if (typeof tabId === 'string' && tabs.some((tab) => tab.id === tabId && tab.slotId === slotId)) {
				frameTabs[slotId] = tabId;
			}
		}
	}
	const activeTabId =
		typeof stored.activeTabId === 'string' && ids.has(stored.activeTabId) ? stored.activeTabId : (tabs[0]?.id ?? null);
	const activeSlot = tabs.find((tab) => tab.id === activeTabId)?.slotId;
	const panes = restorePanes(stored.panes, tabs);
	// Место активной вкладки не на экране — сплит не восстанавливается.
	const workspace: Workspace = {
		tabs,
		activeTabId: null,
		frameTabs,
		recent,
		panes: panes.some((pane) => pane.slotId === activeSlot) ? panes : [],
		chats: restoreChats(stored.chats, tabs, frameTabs),
		// Отдельное окно перезагрузку не переживает (Р188).
		detached: null,
	};
	return activeTabId === null ? workspace : activateTab(workspace, activeTabId);
}

/** Чаты места — вкладки этого места, без повторов, от двух до предела, и среди них — чат в фокусе. */
function restoreChats(
	raw: unknown,
	tabs: ReadonlyArray<Tab>,
	frameTabs: Readonly<Record<string, string>>,
): Readonly<Record<string, ReadonlyArray<Chat>>> {
	if (typeof raw !== 'object' || raw === null) return {};
	const result: Record<string, ReadonlyArray<Chat>> = {};
	for (const [slotId, list] of Object.entries(raw)) {
		if (!Array.isArray(list) || list.length < 2 || list.length > MAX_CHATS) continue;
		const chats: Array<Chat> = [];
		for (const item of list) {
			const chat = (typeof item === 'object' && item !== null ? item : {}) as Partial<Record<keyof Chat, unknown>>;
			if (typeof chat.tabId !== 'string' || typeof chat.weight !== 'number' || !(chat.weight > 0)) break;
			if (!tabs.some((tab) => tab.id === chat.tabId && tab.slotId === slotId)) break;
			if (chats.some((other) => other.tabId === chat.tabId)) break;
			chats.push({tabId: chat.tabId, weight: chat.weight});
		}
		if (chats.length === list.length && chats.some((chat) => chat.tabId === frameTabs[slotId])) result[slotId] = chats;
	}
	return result;
}

function restorePanes(raw: unknown, tabs: ReadonlyArray<Tab>): ReadonlyArray<Pane> {
	if (!Array.isArray(raw)) return [];
	const panes: Array<Pane> = [];
	for (const item of raw.slice(0, MAX_PANES)) {
		if (typeof item !== 'object' || item === null) return [];
		const pane = item as Partial<Record<keyof Pane, unknown>>;
		if (typeof pane.slotId !== 'string' || typeof pane.weight !== 'number' || !(pane.weight > 0)) return [];
		if (!tabs.some((tab) => tab.slotId === pane.slotId) || panes.some((other) => other.slotId === pane.slotId)) return [];
		panes.push({slotId: pane.slotId, weight: pane.weight});
	}
	return panes.length <= 1 ? [] : panes;
}

function restoreTab(raw: unknown, slotIds: ReadonlySet<string>): Array<Tab> {
	if (typeof raw !== 'object' || raw === null) return [];
	const tab = raw as Partial<Record<keyof Tab, unknown>>;
	if (typeof tab.id !== 'string' || typeof tab.slotId !== 'string' || typeof tab.path !== 'string') return [];
	if (!slotIds.has(tab.slotId) || !tab.path.startsWith('/')) return [];
	return [{id: tab.id, slotId: tab.slotId, path: tab.path, label: restoreLabel(tab.label)}];
}

function restoreLabel(raw: unknown): TabLabel | null {
	if (typeof raw !== 'object' || raw === null) return null;
	const label = raw as Partial<Record<keyof TabLabel, unknown>>;
	if (typeof label.title !== 'string') return null;
	return {
		title: label.title,
		subtitle: typeof label.subtitle === 'string' ? label.subtitle : null,
		iconUrl: typeof label.iconUrl === 'string' ? label.iconUrl : null,
	};
}
