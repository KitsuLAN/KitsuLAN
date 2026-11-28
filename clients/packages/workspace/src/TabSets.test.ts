// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, it} from 'vitest';
import {
	type Accounts,
	checkName,
	deleteSet,
	exportSets,
	importSets,
	leaveSet,
	MAX_SETS,
	materialize,
	NO_TAB_SETS,
	openSet,
	parseSets,
	renameSet,
	restoreTabSets,
	saveAs,
	snapshot,
	stepSet,
	syncActive,
	type TabSets,
} from './TabSets';
import {activateTab, closeTab, detachTab, EMPTY_WORKSPACE, openBeside, openTab, type Workspace} from './WorkspaceTabs';

/** Места A, B, C — аккаунты a, b, c; `missing` — аккаунтов, которых на устройстве нет. */
function accounts(missing: ReadonlyArray<string> = []): Accounts {
	const bySlot: Record<string, string> = {A: 'host::a', B: 'host::b', C: 'other::c'};
	let next = 0;
	return {
		accountOf: (slotId) => bySlot[slotId] ?? null,
		slotOf: (account) => {
			const slot = Object.keys(bySlot).find((key) => bySlot[key] === account);
			return slot === undefined || missing.includes(slot) ? null : slot;
		},
		slotIds: new Set(Object.keys(bySlot).filter((slot) => !missing.includes(slot))),
		newId: () => `n${next++}`,
	};
}

/** Общий и флуд аккаунта A, личные B; активен флуд. */
function work(): Workspace {
	let ws = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/channels/g/general', activate: true});
	ws = openTab(ws, {id: 'b1', slotId: 'B', path: '/channels/@me/dm', activate: true});
	return openTab(ws, {id: 'a2', slotId: 'A', path: '/channels/g/flood', activate: true});
}

/** Новости аккаунта C — другой набор вкладок. */
function play(): Workspace {
	return openTab(EMPTY_WORKSPACE, {id: 'c1', slotId: 'C', path: '/channels/h/news', activate: true});
}

const paths = (ws: Workspace | null) => ws?.tabs.map((tab) => tab.path) ?? [];
const activePath = (ws: Workspace | null) => ws?.tabs.find((tab) => tab.id === ws.activeTabId)?.path;

describe('saving and opening sets', () => {
	it('saves the tabs as a set in use and remembers the loose tabs', () => {
		const state = saveAs(NO_TAB_SETS, work(), '  Работа ', accounts());
		expect(state.sets.map((set) => set.name)).toEqual(['Работа']);
		expect(state.active).toBe(0);
		expect(state.sets[0].tabs.map((tab) => tab.account)).toEqual(['host::a', 'host::b', 'host::a']);
		expect(state.sets[0].active).toBe(2);
		expect(paths(state.loose)).toEqual(paths(work()));
	});

	it('opens another set with its tabs and keeps the loose tabs of the first entry', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		state = saveAs(state, play(), 'Игры', accounts());
		const back = openSet(state, 0, play(), accounts());
		expect(back.state.active).toBe(0);
		expect(paths(back.workspace)).toEqual(['/channels/g/general', '/channels/@me/dm', '/channels/g/flood']);
		expect(activePath(back.workspace)).toBe('/channels/g/flood');
		expect(paths(back.state.loose)).toEqual(paths(work()));
	});

	it('steps through sets in a circle', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		state = saveAs(state, play(), 'Игры', accounts());
		expect(stepSet(state, 1)).toBe(0);
		expect(stepSet(state, -1)).toBe(0);
		expect(stepSet({...state, active: null}, -1)).toBe(1);
		expect(stepSet(NO_TAB_SETS, 1)).toBeNull();
	});

	it('leaving a set brings the loose tabs back', () => {
		const state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		const left = leaveSet(state, accounts());
		expect(left.state.active).toBeNull();
		expect(paths(left.workspace)).toEqual(paths(work()));
	});

	it('the set in use follows every change of the tabs', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		const ws = closeTab(work(), 'b1');
		state = syncActive(state, ws, accounts());
		expect(state.sets[0].tabs.map((tab) => tab.path)).toEqual(['/channels/g/general', '/channels/g/flood']);
		expect(syncActive(state, ws, accounts())).toBe(state);
	});

	it('keeps the split and the chats beside', () => {
		let ws = openBeside(activateTab(work(), 'a2'), 'b1');
		ws = openBeside(activateTab(ws, 'a2'), 'a1', 'left');
		const set = snapshot('Сплит', ws, accounts());
		expect(set.panes.map((pane) => pane.account)).toEqual(['host::a', 'host::b']);
		expect(set.chats['host::a'].map((chat) => set.tabs[chat.tab].path)).toEqual(['/channels/g/general', '/channels/g/flood']);
		const back = materialize(set, accounts());
		expect(back.panes.map((pane) => pane.slotId)).toEqual(['A', 'B']);
		expect(Object.values(back.chats)[0].map((chat) => back.tabs.find((tab) => tab.id === chat.tabId)?.path)).toEqual([
			'/channels/g/general',
			'/channels/g/flood',
		]);
		expect(activePath(back)).toBe('/channels/g/general');
	});

	it('does not carry the separate window into a set (R193)', () => {
		const set = snapshot('Работа', detachTab(work(), 'a1'), accounts());
		expect(materialize(set, accounts()).detached).toBeNull();
		expect(set.tabs).toHaveLength(3);
	});
});

describe('accounts that are not on this device', () => {
	it('opens without their tabs but keeps them in the set', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		state = saveAs(state, play(), 'Игры', accounts());
		const onLaptop = accounts(['B']);
		const opened = openSet(state, 0, play(), onLaptop);
		expect(paths(opened.workspace)).toEqual(['/channels/g/general', '/channels/g/flood']);
		const synced = syncActive(opened.state, opened.workspace ?? EMPTY_WORKSPACE, onLaptop);
		expect(synced.sets[0].tabs.map((tab) => tab.path)).toContain('/channels/@me/dm');
	});

	it('leaves out tabs of slots where nobody is signed in', () => {
		const ws = openTab(work(), {id: 'x1', slotId: 'X', path: '/', activate: false});
		expect(snapshot('Работа', ws, accounts()).tabs).toHaveLength(3);
	});
});

describe('names and limits', () => {
	it('checks names regardless of case and the limit of sets', () => {
		let state: TabSets = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		expect(checkName(state, 'работа')).toBe('exists');
		expect(checkName(state, '  ')).toBe('empty');
		expect(checkName(state, 'Работа', 0)).toBe('ok');
		for (let i = state.sets.length; i < MAX_SETS; i++) state = saveAs(state, work(), `Набор ${i}`, accounts());
		expect(state.sets).toHaveLength(MAX_SETS);
		expect(checkName(state, 'Ещё один')).toBe('full');
		expect(saveAs(state, work(), 'Ещё один', accounts())).toBe(state);
	});

	it('renames and deletes; deleting the set in use leaves the tabs loose', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		state = saveAs(state, play(), 'Игры', accounts());
		expect(renameSet(state, 0, 'игры')).toBe(state);
		state = renameSet(state, 0, 'Дела');
		expect(state.sets.map((set) => set.name)).toEqual(['Дела', 'Игры']);
		const deleted = deleteSet(state, 1);
		expect(deleted.active).toBeNull();
		expect(deleted.sets.map((set) => set.name)).toEqual(['Дела']);
		expect(deleteSet({...state, active: 1}, 0).active).toBe(0);
	});
});

describe('files and accounts', () => {
	it('round-trips through the shared format', () => {
		const state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		const parsed = parseSets(exportSets(state.sets));
		expect(parsed).toEqual(state.sets);
	});

	it('rejects a foreign file and drops broken sets', () => {
		expect(parseSets('not json')).toBeNull();
		expect(parseSets('{"format":"other","version":1,"sets":[]}')).toBeNull();
		const text = JSON.stringify({
			format: 'kitsulan.tab-sets',
			version: 1,
			sets: [{name: 'Пусто', tabs: []}, {name: 'Годный', tabs: [{account: 'host::a', path: '/channels/g/general'}]}, 7],
		});
		expect(parseSets(text)?.map((set) => set.name)).toEqual(['Годный']);
	});

	it('imports: same name replaces, new ones are added up to the limit', () => {
		let state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		const incoming = [snapshot('РАБОТА', play(), accounts()), snapshot('Игры', play(), accounts())];
		const result = importSets(state, incoming);
		expect(result.replaced).toBe(1);
		expect(result.added).toBe(1);
		expect(result.reopen).toBe(true);
		expect(result.state.sets.map((set) => set.name)).toEqual(['Работа', 'Игры']);
		expect(result.state.sets[0].tabs.map((tab) => tab.path)).toEqual(['/channels/h/news']);
		for (let i = 2; i < MAX_SETS; i++) state = saveAs(state, work(), `Набор ${i}`, accounts());
		state = saveAs(state, work(), 'Последний', accounts());
		expect(importSets(state, [snapshot('Новый', play(), accounts())]).skipped).toBe(1);
	});

	it('survives garbage in storage', () => {
		expect(restoreTabSets(null)).toEqual(NO_TAB_SETS);
		const state = saveAs(NO_TAB_SETS, work(), 'Работа', accounts());
		const restored = restoreTabSets(JSON.parse(JSON.stringify(state)));
		expect(restored.sets).toEqual(state.sets);
		expect(restored.active).toBe(0);
		expect(restoreTabSets({sets: state.sets, active: 5}).active).toBeNull();
	});
});
