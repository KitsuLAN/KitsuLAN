// SPDX-License-Identifier: AGPL-3.0-or-later
// Наборы вкладок «Мастерской» (Р182, Р190–Р194) — как в larperCord: именованные группы вкладок, которые
// меняются разом, как рабочие столы. Пока набор в работе, всё, что делают с вкладками, сохраняется в
// него само; без набора вкладки свободные, и «Выйти из набора» возвращает их такими, какими они были при
// входе в набор.
//
// Набор ссылается на аккаунты, а не на места колонки: место — у устройства, а аккаунт
// (`инстанс::пользователь`) — один на любом устройстве. Поэтому формат один и на устройстве, и в файле,
// и в аккаунте на ядре (Р192). Вкладки аккаунтов, которых на устройстве нет, набор хранит, но не
// показывает: появится аккаунт — появятся и они. Модуль без React и DOM, как и правила вкладок.

import {restoreWorkspace, type TabLabel, type Workspace} from './WorkspaceTabs';

/** Наборов — сколько помещается в меню (Р191). */
export const MAX_SETS = 10;
/** Длина имени в символах. */
export const MAX_SET_NAME = 48;

export interface SetTab {
	/** Аккаунт вкладки: `инстанс::пользователь`. */
	readonly account: string;
	readonly path: string;
	readonly label: TabLabel | null;
}

export interface SetPane {
	readonly account: string;
	readonly weight: number;
}

/** Чат рядом: номер вкладки в наборе и доля. */
export interface SetChat {
	readonly tab: number;
	readonly weight: number;
}

export interface TabSet {
	readonly name: string;
	readonly tabs: ReadonlyArray<SetTab>;
	/** Активная вкладка — номер в `tabs`; -1 — нет. */
	readonly active: number;
	/** Сплит оболочки; пусто — одна панель. */
	readonly panes: ReadonlyArray<SetPane>;
	/** Аккаунт → чаты рядом в его окне. */
	readonly chats: Readonly<Record<string, ReadonlyArray<SetChat>>>;
}

export interface TabSets {
	readonly sets: ReadonlyArray<TabSet>;
	/** Набор в работе — номер в `sets`; `null` — вкладки свободные. */
	readonly active: number | null;
	/** Свободные вкладки на момент входа в набор: их возвращает «Выйти из набора». */
	readonly loose: Workspace | null;
}

export const NO_TAB_SETS: TabSets = {sets: [], active: null, loose: null};

/** Места колонки и аккаунты в них — их знает оболочка. */
export interface Accounts {
	/** Аккаунт места; `null` — в месте никто не вошёл. */
	readonly accountOf: (slotId: string) => string | null;
	/** Место аккаунта на этом устройстве; `null` — аккаунта здесь нет. */
	readonly slotOf: (account: string) => string | null;
	/** Все места колонки. */
	readonly slotIds: ReadonlySet<string>;
	/** Новый номер вкладки. */
	readonly newId: () => string;
}

/** Имя, как его хранить: без пробелов по краям, не длиннее предела. */
export function cleanName(raw: string): string {
	return [...raw.trim()].slice(0, MAX_SET_NAME).join('').trim();
}

/** Набор с этим именем: имена без учёта регистра — «Работа» и «работа» одно. */
export function findSet(state: TabSets, name: string): number {
	const key = name.toLocaleLowerCase();
	return state.sets.findIndex((set) => set.name.toLocaleLowerCase() === key);
}

export type NameCheck = 'ok' | 'empty' | 'exists' | 'full';

/** Можно ли сохранить новый набор с этим именем (или дать его набору `renaming`). */
export function checkName(state: TabSets, rawName: string, renaming: number | null = null): NameCheck {
	const name = cleanName(rawName);
	if (name === '') return 'empty';
	const existing = findSet(state, name);
	if (existing >= 0 && existing !== renaming) return 'exists';
	if (renaming === null && state.sets.length >= MAX_SETS) return 'full';
	return 'ok';
}

/**
 * Вкладки сейчас — набором. Вкладки мест, где никто не вошёл, в набор не идут: у них нет аккаунта.
 * Вкладки прежнего набора, чьих аккаунтов на устройстве нет, остаются в конце.
 */
export function snapshot(name: string, workspace: Workspace, accounts: Accounts, previous?: TabSet): TabSet {
	const tabs: Array<SetTab> = [];
	const index = new Map<string, number>();
	for (const tab of workspace.tabs) {
		const account = accounts.accountOf(tab.slotId);
		if (account === null) continue;
		index.set(tab.id, tabs.length);
		tabs.push({account, path: tab.path, label: tab.label});
	}
	if (previous !== undefined) {
		for (const tab of previous.tabs) if (accounts.slotOf(tab.account) === null) tabs.push(tab);
	}
	const panes = workspace.panes.flatMap((pane) => {
		const account = accounts.accountOf(pane.slotId);
		return account === null ? [] : [{account, weight: pane.weight}];
	});
	const chats: Record<string, ReadonlyArray<SetChat>> = {};
	for (const [slotId, list] of Object.entries(workspace.chats)) {
		const account = accounts.accountOf(slotId);
		if (account === null) continue;
		const mapped = list.flatMap((chat) => {
			const tab = index.get(chat.tabId);
			return tab === undefined ? [] : [{tab, weight: chat.weight}];
		});
		if (mapped.length >= 2) chats[account] = mapped;
	}
	return {
		name,
		tabs,
		active: workspace.activeTabId === null ? -1 : (index.get(workspace.activeTabId) ?? -1),
		panes: panes.length >= 2 ? panes : [],
		chats,
	};
}

/** Вкладки набора на этом устройстве: аккаунтов, которых здесь нет, — пропускаются. */
export function materialize(set: TabSet, accounts: Accounts): Workspace {
	const ids = set.tabs.map((tab) => (accounts.slotOf(tab.account) === null ? null : accounts.newId()));
	const tabs = set.tabs.flatMap((tab, i) => {
		const slotId = accounts.slotOf(tab.account);
		const id = ids[i];
		return slotId === null || id === null ? [] : [{id, slotId, path: tab.path, label: tab.label}];
	});
	const activeTabId = set.active >= 0 ? (ids[set.active] ?? null) : null;
	// Окно места показывает активную вкладку, если она его, иначе — первую свою.
	const frameTabs: Record<string, string> = {};
	const activeSlot = tabs.find((tab) => tab.id === activeTabId)?.slotId;
	if (activeSlot !== undefined && activeTabId !== null) frameTabs[activeSlot] = activeTabId;
	for (const tab of tabs) if (!(tab.slotId in frameTabs)) frameTabs[tab.slotId] = tab.id;
	const chats: Record<string, Array<{tabId: string; weight: number}>> = {};
	for (const [account, list] of Object.entries(set.chats)) {
		const slotId = accounts.slotOf(account);
		if (slotId === null) continue;
		const mapped = list.flatMap((chat) => {
			const id = ids[chat.tab];
			return id === null || id === undefined ? [] : [{tabId: id, weight: chat.weight}];
		});
		if (mapped.length < 2) continue;
		chats[slotId] = mapped;
		// Чаты рядом показывают окно места — среди них его вкладка.
		if (!mapped.some((chat) => chat.tabId === frameTabs[slotId])) frameTabs[slotId] = mapped[0].tabId;
	}
	const panes = set.panes.flatMap((pane) => {
		const slotId = accounts.slotOf(pane.account);
		return slotId === null ? [] : [{slotId, weight: pane.weight}];
	});
	const recent = [activeTabId, ...tabs.map((tab) => tab.id).filter((id) => id !== activeTabId)].filter(
		(id): id is string => id !== null,
	);
	return restoreWorkspace({tabs, activeTabId, frameTabs, recent, panes, chats}, accounts.slotIds);
}

/** Вкладки после действия с наборами: `null` — вкладки прежние. */
export interface SetsChange {
	readonly state: TabSets;
	readonly workspace: Workspace | null;
}

/**
 * «Сохранить вкладки как набор…»: новый — в конце, и он в работе. Свободные вкладки запоминаются,
 * если набора в работе не было. Имя не подходит или сохранять нечего — ничего.
 */
export function saveAs(state: TabSets, workspace: Workspace, rawName: string, accounts: Accounts): TabSets {
	if (checkName(state, rawName) !== 'ok') return state;
	const set = snapshot(cleanName(rawName), workspace, accounts);
	if (set.tabs.length === 0) return state;
	return {
		sets: [...state.sets, set],
		active: state.sets.length,
		loose: state.active === null ? workspace : state.loose,
	};
}

/** Перейти к набору: вкладки — его. Набор в работе уже сохранён (`syncActive`). */
export function openSet(state: TabSets, index: number, workspace: Workspace, accounts: Accounts): SetsChange {
	const set = state.sets[index];
	if (set === undefined || index === state.active) return {state, workspace: null};
	return {
		state: {...state, active: index, loose: state.active === null ? workspace : state.loose},
		workspace: materialize(set, accounts),
	};
}

/** Следующий (или предыдущий) набор по кругу; ни одного в работе — первый (или последний). */
export function stepSet(state: TabSets, step: 1 | -1): number | null {
	const count = state.sets.length;
	if (count === 0) return null;
	if (state.active === null) return step === 1 ? 0 : count - 1;
	return (state.active + step + count) % count;
}

/** «Выйти из набора»: свободные вкладки — те, что были при входе. */
export function leaveSet(state: TabSets, accounts: Accounts): SetsChange {
	if (state.active === null) return {state, workspace: null};
	const loose = state.loose === null ? null : restoreWorkspace(JSON.parse(JSON.stringify(state.loose)), accounts.slotIds);
	return {state: {...state, active: null, loose: null}, workspace: loose};
}

export function renameSet(state: TabSets, index: number, rawName: string): TabSets {
	if (state.sets[index] === undefined || checkName(state, rawName, index) !== 'ok') return state;
	const name = cleanName(rawName);
	return {...state, sets: state.sets.map((set, i) => (i === index ? {...set, name} : set))};
}

/** Удалить набор; был в работе — вкладки остаются свободными. */
export function deleteSet(state: TabSets, index: number): TabSets {
	if (state.sets[index] === undefined) return state;
	const sets = state.sets.filter((_, i) => i !== index);
	if (state.active === index) return {sets, active: null, loose: null};
	const active = state.active !== null && state.active > index ? state.active - 1 : state.active;
	return {...state, sets, active};
}

/** Набор в работе — вкладки сейчас: он сохраняется сам при каждом их изменении (Р190). */
export function syncActive(state: TabSets, workspace: Workspace, accounts: Accounts): TabSets {
	if (state.active === null) return state;
	const previous = state.sets[state.active];
	if (previous === undefined) return state;
	const next = snapshot(previous.name, workspace, accounts, previous);
	if (JSON.stringify(next) === JSON.stringify(previous)) return state;
	return {...state, sets: state.sets.map((set, i) => (i === state.active ? next : set))};
}

const FORMAT = 'kitsulan.tab-sets';
const FORMAT_VERSION = 1;

/** Наборы для файла и аккаунта — читаемый JSON. */
export function exportSets(sets: ReadonlyArray<TabSet>): string {
	return JSON.stringify({format: FORMAT, version: FORMAT_VERSION, sets}, null, 2);
}

/** Наборы из файла или аккаунта; не наш формат — `null`. Негодные наборы и вкладки отбрасываются. */
export function parseSets(text: string): Array<TabSet> | null {
	let raw: unknown;
	try {
		raw = JSON.parse(text);
	} catch {
		return null;
	}
	if (typeof raw !== 'object' || raw === null) return null;
	const file = raw as {format?: unknown; version?: unknown; sets?: unknown};
	if (file.format !== FORMAT || file.version !== FORMAT_VERSION || !Array.isArray(file.sets)) return null;
	return file.sets.flatMap((set) => restoreSet(set));
}

export interface ImportResult {
	readonly state: TabSets;
	readonly added: number;
	/** Наборы с тем же именем — заменены. */
	readonly replaced: number;
	/** Не поместились: наборов уже предел. */
	readonly skipped: number;
	/** Заменён набор в работе — его вкладки надо показать заново. */
	readonly reopen: boolean;
}

/** Добавить наборы из файла или аккаунта: набор с тем же именем заменяется, лишние сверх предела — нет. */
export function importSets(state: TabSets, incoming: ReadonlyArray<TabSet>): ImportResult {
	let sets = [...state.sets];
	let added = 0;
	let replaced = 0;
	let skipped = 0;
	let reopen = false;
	for (const set of incoming) {
		const existing = findSet({...state, sets}, set.name);
		if (existing >= 0) {
			sets[existing] = {...set, name: sets[existing].name};
			replaced += 1;
			if (existing === state.active) reopen = true;
		} else if (sets.length >= MAX_SETS) {
			skipped += 1;
		} else {
			sets = [...sets, set];
			added += 1;
		}
	}
	return {state: {...state, sets}, added, replaced, skipped, reopen};
}

/** Сохранённое состояние, проверенное: из хранилища может прийти что угодно. */
export function restoreTabSets(raw: unknown): TabSets {
	if (typeof raw !== 'object' || raw === null) return NO_TAB_SETS;
	const stored = raw as {sets?: unknown; active?: unknown; loose?: unknown};
	const sets = Array.isArray(stored.sets) ? stored.sets.flatMap((set) => restoreSet(set)).slice(0, MAX_SETS) : [];
	const active =
		typeof stored.active === 'number' && Number.isInteger(stored.active) && sets[stored.active] !== undefined
			? stored.active
			: null;
	const loose = active !== null && typeof stored.loose === 'object' && stored.loose !== null ? (stored.loose as Workspace) : null;
	return {sets, active, loose};
}

function restoreSet(raw: unknown): Array<TabSet> {
	if (typeof raw !== 'object' || raw === null) return [];
	const set = raw as {name?: unknown; tabs?: unknown; active?: unknown; panes?: unknown; chats?: unknown};
	if (typeof set.name !== 'string' || cleanName(set.name) === '' || !Array.isArray(set.tabs)) return [];
	const tabs = set.tabs.flatMap((tab) => restoreSetTab(tab));
	if (tabs.length !== set.tabs.length || tabs.length === 0) return [];
	const active =
		typeof set.active === 'number' && Number.isInteger(set.active) && set.active < tabs.length && set.active >= -1
			? set.active
			: -1;
	const panes = Array.isArray(set.panes)
		? set.panes.flatMap((pane) => {
				const p = (typeof pane === 'object' && pane !== null ? pane : {}) as {account?: unknown; weight?: unknown};
				return typeof p.account === 'string' && typeof p.weight === 'number' && p.weight > 0
					? [{account: p.account, weight: p.weight}]
					: [];
			})
		: [];
	const chats: Record<string, ReadonlyArray<SetChat>> = {};
	if (typeof set.chats === 'object' && set.chats !== null) {
		for (const [account, list] of Object.entries(set.chats)) {
			if (!Array.isArray(list)) continue;
			const mapped = list.flatMap((chat) => {
				const c = (typeof chat === 'object' && chat !== null ? chat : {}) as {tab?: unknown; weight?: unknown};
				return typeof c.tab === 'number' && Number.isInteger(c.tab) && c.tab >= 0 && c.tab < tabs.length &&
					typeof c.weight === 'number' && c.weight > 0
					? [{tab: c.tab, weight: c.weight}]
					: [];
			});
			if (mapped.length >= 2 && mapped.length === list.length) chats[account] = mapped;
		}
	}
	return [{name: cleanName(set.name), tabs, active, panes: panes.length >= 2 ? panes : [], chats}];
}

function restoreSetTab(raw: unknown): Array<SetTab> {
	if (typeof raw !== 'object' || raw === null) return [];
	const tab = raw as {account?: unknown; path?: unknown; label?: unknown};
	if (typeof tab.account !== 'string' || tab.account === '' || typeof tab.path !== 'string' || !tab.path.startsWith('/')) {
		return [];
	}
	const label = typeof tab.label === 'object' && tab.label !== null ? (tab.label as Partial<TabLabel>) : null;
	return [
		{
			account: tab.account,
			path: tab.path,
			label:
				label !== null && typeof label.title === 'string'
					? {
							title: label.title,
							subtitle: typeof label.subtitle === 'string' ? label.subtitle : null,
							iconUrl: typeof label.iconUrl === 'string' ? label.iconUrl : null,
						}
					: null,
		},
	];
}
