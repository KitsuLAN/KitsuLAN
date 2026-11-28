// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, it} from 'vitest';
import {
	activateTab,
	activeTab,
	closeTab,
	EMPTY_WORKSPACE,
	frameNavigated,
	moveTab,
	openTab,
	removeSlot,
	restoreWorkspace,
	setLabel,
	showSlot,
	slotPaths,
	tabForDigit,
	type Workspace,
} from './WorkspaceTabs';

/** Две вкладки аккаунта A (общий, флуд) и одна — B (личные); активна флуд. */
function sample(): Workspace {
	let ws = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/channels/g/general', activate: true});
	ws = openTab(ws, {id: 'b1', slotId: 'B', path: '/channels/@me/dm', activate: true});
	ws = openTab(ws, {id: 'a2', slotId: 'A', path: '/channels/g/flood', activate: true});
	return ws;
}

const ids = (ws: Workspace) => ws.tabs.map((tab) => tab.id);

describe('openTab', () => {
	it('opens next to the active tab and activates it', () => {
		const ws = sample();
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
		expect(ws.activeTabId).toBe('a2');
		expect(ws.frameTabs).toEqual({A: 'a2', B: 'b1'});
	});

	it('opens in the background without moving the frame of its slot', () => {
		const ws = openTab(sample(), {id: 'a3', slotId: 'A', path: '/channels/g/news', activate: false});
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2', 'a3']);
		expect(ws.activeTabId).toBe('a2');
		expect(ws.frameTabs.A).toBe('a2');
	});

	it('shows an already open tab instead of a duplicate', () => {
		const ws = openTab(sample(), {id: 'x', slotId: 'A', path: '/channels/g/general', activate: true});
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
		expect(ws.activeTabId).toBe('a1');
		expect(ws.frameTabs.A).toBe('a1');
	});

	it('activates the very first tab even in the background', () => {
		const ws = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/home', activate: false});
		expect(ws.activeTabId).toBe('a1');
	});
});

describe('closeTab', () => {
	it('activates the right neighbour, then the left one', () => {
		let ws = activateTab(sample(), 'b1');
		ws = closeTab(ws, 'b1');
		expect(ws.activeTabId).toBe('a2');
		ws = closeTab(ws, 'a2');
		expect(ws.activeTabId).toBe('a1');
	});

	it('never closes the last tab', () => {
		const one = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/home', activate: true});
		expect(closeTab(one, 'a1')).toBe(one);
	});

	it('hands the frame of the slot to its most recent remaining tab', () => {
		let ws = activateTab(sample(), 'a1');
		ws = activateTab(ws, 'a2');
		ws = activateTab(ws, 'b1');
		ws = closeTab(ws, 'a2');
		expect(ws.frameTabs.A).toBe('a1');
		ws = closeTab(ws, 'a1');
		expect(ws.frameTabs.A).toBeUndefined();
	});
});

describe('frameNavigated', () => {
	it('changes the path of the tab the frame shows, like a browser tab', () => {
		const ws = frameNavigated(sample(), 'A', '/channels/g/news');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/news');
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
	});

	it('drops the old label until the frame sends a new one', () => {
		let ws = setLabel(sample(), 'A', '/channels/g/flood', {title: '#флуд', subtitle: 'Нора', iconUrl: null});
		ws = frameNavigated(ws, 'A', '/channels/g/news');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.label).toBeNull();
	});

	it('switches to a tab already open at that path and keeps the current one', () => {
		const ws = frameNavigated(sample(), 'A', '/channels/g/general');
		expect(ws.activeTabId).toBe('a1');
		expect(ws.frameTabs.A).toBe('a1');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood');
	});

	it('leaves a slot without tabs alone: showing the slot opens its tab', () => {
		const ws = sample();
		expect(frameNavigated(ws, 'C', '/channels/@me')).toBe(ws);
	});

	it('ignores a report of the path the frame already shows', () => {
		const ws = sample();
		expect(frameNavigated(ws, 'A', '/channels/g/flood')).toBe(ws);
	});
});

describe('showSlot', () => {
	it('shows the tab the frame of the slot shows', () => {
		const ws = showSlot(sample(), 'B', '/channels/@me', 'new');
		expect(ws.activeTabId).toBe('b1');
	});

	it('opens a tab where the frame is when the slot has none', () => {
		const ws = showSlot(sample(), 'C', '/home', 'c1');
		expect(activeTab(ws)).toMatchObject({id: 'c1', slotId: 'C', path: '/home'});
	});

	it('does nothing when the slot is already shown', () => {
		const ws = sample();
		expect(showSlot(ws, 'A', '/home', 'new')).toBe(ws);
	});
});

describe('removeSlot', () => {
	it('drops the tabs of the slot and shows the most recent other tab', () => {
		const ws = removeSlot(sample(), 'A');
		expect(ids(ws)).toEqual(['b1']);
		expect(ws.activeTabId).toBe('b1');
		expect(ws.frameTabs).toEqual({B: 'b1'});
	});
});

describe('moveTab and tabForDigit', () => {
	it('moves a tab and picks tabs by digit, nine being the last', () => {
		const ws = moveTab(sample(), 'a2', 0);
		expect(ids(ws)).toEqual(['a2', 'a1', 'b1']);
		expect(tabForDigit(ws, 1)?.id).toBe('a2');
		expect(tabForDigit(ws, 3)?.id).toBe('b1');
		expect(tabForDigit(ws, 5)).toBeNull();
		expect(tabForDigit(ws, 9)?.id).toBe('b1');
	});
});

describe('labels and paths', () => {
	it('labels every tab of the slot with that path', () => {
		const ws = setLabel(sample(), 'A', '/channels/g/general', {title: '#общий', subtitle: 'Нора', iconUrl: null});
		expect(ws.tabs.find((tab) => tab.id === 'a1')?.label?.title).toBe('#общий');
		expect(slotPaths(ws, 'A')).toEqual(['/channels/g/general', '/channels/g/flood']);
	});
});

describe('restoreWorkspace', () => {
	it('round-trips through JSON and drops tabs of removed slots', () => {
		const ws = sample();
		const restored = restoreWorkspace(JSON.parse(JSON.stringify(ws)), new Set(['A']));
		expect(ids(restored)).toEqual(['a1', 'a2']);
		expect(restored.activeTabId).toBe('a2');
		expect(restored.frameTabs).toEqual({A: 'a2'});
	});

	it('survives garbage', () => {
		expect(restoreWorkspace('nope', new Set(['A']))).toEqual(EMPTY_WORKSPACE);
		const odd = restoreWorkspace({tabs: [{id: 1}, {id: 'x', slotId: 'A', path: 'relative'}]}, new Set(['A']));
		expect(odd.tabs).toEqual([]);
	});
});
