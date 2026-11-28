// SPDX-License-Identifier: AGPL-3.0-or-later
// Вкладки «Мастерской» (Ш5.4г, Р180): одна полоса на все инстансы, вкладка — место колонки (окно
// аккаунта) и адрес в нём. Вкладка ведёт себя как вкладка браузера: переход внутри окна меняет её
// адрес, новая открывается явно. Окно у аккаунта одно (Р109), поэтому у каждого места есть «своя»
// вкладка — та, чей адрес окно сейчас показывает; переход на другую вкладку того же места ведёт окно
// на её адрес. Модуль без React и DOM: те же правила потом повторит GPUI.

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

export interface Workspace {
	readonly tabs: ReadonlyArray<Tab>;
	readonly activeTabId: string | null;
	/** Место → вкладка, чей адрес окно места сейчас показывает. */
	readonly frameTabs: Readonly<Record<string, string>>;
	/** Недавние вкладки, первая — самая свежая: кого показать при выборе места. */
	readonly recent: ReadonlyArray<string>;
}

export const EMPTY_WORKSPACE: Workspace = {tabs: [], activeTabId: null, frameTabs: {}, recent: []};

export function activeTab(workspace: Workspace): Tab | null {
	return workspace.tabs.find((tab) => tab.id === workspace.activeTabId) ?? null;
}

function tabById(workspace: Workspace, id: string): Tab | null {
	return workspace.tabs.find((tab) => tab.id === id) ?? null;
}

function withoutKey(record: Readonly<Record<string, string>>, key: string): Record<string, string> {
	const next = {...record};
	delete next[key];
	return next;
}

/** Сделать вкладку активной: её окно показывает её адрес, она — самая свежая. */
export function activateTab(workspace: Workspace, id: string): Workspace {
	const tab = tabById(workspace, id);
	if (tab === null) return workspace;
	return {
		...workspace,
		activeTabId: id,
		frameTabs: {...workspace.frameTabs, [tab.slotId]: id},
		recent: [id, ...workspace.recent.filter((other) => other !== id)],
	};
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
	const existing = workspace.tabs.find((tab) => tab.slotId === open.slotId && tab.path === open.path);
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
 * справа, нет её — слева, как в браузере.
 */
export function closeTab(workspace: Workspace, id: string): Workspace {
	const index = workspace.tabs.findIndex((tab) => tab.id === id);
	if (index < 0 || workspace.tabs.length === 1) return workspace;
	const closed = workspace.tabs[index];
	const tabs = workspace.tabs.filter((tab) => tab.id !== id);
	const recent = workspace.recent.filter((other) => other !== id);
	let frameTabs: Record<string, string> = {...workspace.frameTabs};
	if (frameTabs[closed.slotId] === id) {
		const fallback = recent.find((other) => tabs.some((tab) => tab.id === other && tab.slotId === closed.slotId));
		frameTabs = fallback === undefined ? withoutKey(frameTabs, closed.slotId) : {...frameTabs, [closed.slotId]: fallback};
	}
	const next: Workspace = {...workspace, tabs, recent, frameTabs};
	if (workspace.activeTabId !== id) return next;
	const neighbour = tabs[Math.min(index, tabs.length - 1)];
	return activateTab({...next, activeTabId: null}, neighbour.id);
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
	// Такой адрес уже открыт другой вкладкой этого места — окно теперь показывает её, а своя вкладка
	// остаётся на прежнем адресе: ярлык не пропадает и не прыгает.
	const twin = workspace.tabs.find((tab) => tab.slotId === slotId && tab.path === path && tab.id !== own.id);
	if (twin !== undefined) {
		if (workspace.activeTabId === own.id) return activateTab(workspace, twin.id);
		return {...workspace, frameTabs: {...workspace.frameTabs, [slotId]: twin.id}};
	}
	const tabs = workspace.tabs.map((tab) => (tab.id === own.id ? {...tab, path, label: null} : tab));
	return {...workspace, tabs};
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
	return openTab(workspace, {id: newId, slotId, path, activate: true});
}

/** Место убрали из колонки — его вкладки уходят. */
export function removeSlot(workspace: Workspace, slotId: string): Workspace {
	const tabs = workspace.tabs.filter((tab) => tab.slotId !== slotId);
	const recent = workspace.recent.filter((id) => tabs.some((tab) => tab.id === id));
	const next: Workspace = {...workspace, tabs, recent, frameTabs: withoutKey(workspace.frameTabs, slotId)};
	if (tabs.some((tab) => tab.id === workspace.activeTabId)) return next;
	const fallback = recent[0] ?? tabs[0]?.id;
	return fallback === undefined ? {...next, activeTabId: null} : activateTab({...next, activeTabId: null}, fallback);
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
	const workspace: Workspace = {tabs, activeTabId: null, frameTabs, recent};
	return activeTabId === null ? workspace : activateTab(workspace, activeTabId);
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
