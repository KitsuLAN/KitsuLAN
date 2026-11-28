// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, it} from 'vitest';
import {
	activateTab,
	activeTab,
	attachDetached,
	closeChat,
	closePane,
	closeTab,
	detachedClosed,
	detachTab,
	displayedChats,
	displayedSlots,
	EMPTY_WORKSPACE,
	focusSlot,
	frameNavigated,
	moveTab,
	openBeside,
	openTab,
	removeSlot,
	restoreWorkspace,
	setLabel,
	setChatWeights,
	setPaneWeights,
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

/** Вкладки трёх аккаунтов: A (общий, флуд), B (личные), C (главная); активна флуд. */
function three(): Workspace {
	let ws = sample();
	ws = openTab(ws, {id: 'c1', slotId: 'C', path: '/home', activate: false});
	return activateTab(ws, 'a2');
}

const slots = (ws: Workspace) => displayedSlots(ws).join('');

describe('split', () => {
	it('opens a tab of another account beside the focused pane and focuses it', () => {
		const ws = openBeside(three(), 'b1');
		expect(slots(ws)).toBe('AB');
		expect(ws.activeTabId).toBe('b1');
		expect(ws.panes.map((pane) => pane.weight)).toEqual([1, 1]);
	});

	it('opens on the left side when asked', () => {
		expect(slots(openBeside(three(), 'b1', 'left'))).toBe('BA');
	});

	it('opens a tab of the same account as a chat beside, not as a shell pane', () => {
		const ws = openBeside(three(), 'a1');
		expect(ws.panes).toEqual([]);
		expect(displayedChats(ws, 'A').map((tab) => tab.id)).toEqual(['a2', 'a1']);
		expect(ws.activeTabId).toBe('a1');
	});

	it('focuses an account already on screen instead of adding a pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = openBeside(ws, 'a1');
		expect(slots(ws)).toBe('AB');
		expect(ws.activeTabId).toBe('a1');
	});

	it('inserts right of the focused pane and replaces the rightmost unfocused one past three', () => {
		let ws = openBeside(three(), 'b1');
		ws = activateTab(ws, 'a2');
		ws = openBeside(ws, 'c1');
		expect(slots(ws)).toBe('ACB');
		ws = openTab(ws, {id: 'd1', slotId: 'D', path: '/home', activate: false});
		ws = activateTab(ws, 'a2');
		ws = openBeside(ws, 'd1');
		expect(slots(ws)).toBe('ACD');
		expect(ws.activeTabId).toBe('d1');
	});

	it('puts an account that is not on screen into the focused pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = activateTab(ws, 'c1');
		expect(slots(ws)).toBe('AC');
		expect(ws.activeTabId).toBe('c1');
	});

	it('focuses the pane of a window clicked into', () => {
		let ws = openBeside(three(), 'b1');
		ws = focusSlot(ws, 'A');
		expect(ws.activeTabId).toBe('a2');
		expect(focusSlot(ws, 'C')).toBe(ws);
	});

	it('closing a pane keeps the tabs and focuses the neighbour', () => {
		let ws = openBeside(three(), 'b1');
		ws = closePane(ws, 'B');
		expect(ws.panes).toEqual([]);
		expect(ws.activeTabId).toBe('a2');
		expect(ids(ws)).toContain('b1');
	});

	it('closing the last tab of an account in a pane closes the pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = closeTab(ws, 'b1');
		expect(ws.panes).toEqual([]);
		expect(activeTab(ws)?.slotId).toBe('A');
	});

	it('closing the focused tab keeps focus in its pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = activateTab(ws, 'a1');
		ws = activateTab(ws, 'a2');
		ws = closeTab(ws, 'a2');
		expect(slots(ws)).toBe('AB');
		expect(ws.activeTabId).toBe('a1');
	});

	it('removing a slot drops its pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = removeSlot(ws, 'B');
		expect(ws.panes).toEqual([]);
		expect(activeTab(ws)?.slotId).toBe('A');
	});

	it('takes new weights only for every pane and only positive', () => {
		const ws = openBeside(three(), 'b1');
		expect(setPaneWeights(ws, [2, 1]).panes.map((pane) => pane.weight)).toEqual([2, 1]);
		expect(setPaneWeights(ws, [1])).toBe(ws);
		expect(setPaneWeights(ws, [1, 0])).toBe(ws);
	});

	it('restores the split and drops it when the focused account is not in it', () => {
		const ws = openBeside(three(), 'b1');
		const restored = restoreWorkspace(JSON.parse(JSON.stringify(ws)), new Set(['A', 'B', 'C']));
		expect(slots(restored)).toBe('AB');
		const lost = restoreWorkspace(JSON.parse(JSON.stringify(ws)), new Set(['A', 'C']));
		expect(lost.panes).toEqual([]);
	});
});

describe('one channel, one tab', () => {
	it('a jump to a message in a channel open in another tab shows that tab', () => {
		const ws = frameNavigated(sample(), 'A', '/channels/g/general/m1');
		expect(ws.activeTabId).toBe('a1');
		expect(ws.tabs.find((tab) => tab.id === 'a1')?.path).toBe('/channels/g/general/m1');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood');
	});

	it('a jump to a message in the same channel keeps the tab and its label', () => {
		let ws = setLabel(sample(), 'A', '/channels/g/flood', {title: '#флуд', subtitle: null, iconUrl: null});
		ws = frameNavigated(ws, 'A', '/channels/g/flood/m2');
		expect(ws.activeTabId).toBe('a2');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.label?.title).toBe('#флуд');
	});

	it('opening a channel that is open at a message shows that tab', () => {
		let ws = frameNavigated(sample(), 'A', '/channels/g/general/m1');
		ws = activateTab(ws, 'b1');
		ws = openTab(ws, {id: 'x', slotId: 'A', path: '/channels/g/general', activate: true});
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
		expect(ws.activeTabId).toBe('a1');
	});
});

describe('chats beside', () => {
	/** Аккаунт A: общий и флуд рядом, в фокусе — флуд; ещё вкладка новостей A в фоне. */
	function chatting(): Workspace {
		let ws = openBeside(three(), 'a1', 'left');
		ws = activateTab(ws, 'a2');
		return openTab(ws, {id: 'a3', slotId: 'A', path: '/channels/g/news', activate: false});
	}
	const chats = (ws: Workspace) => displayedChats(ws, 'A').map((tab) => tab.id).join(' ');

	it('opens on the chosen side and focuses the clicked chat', () => {
		const ws = chatting();
		expect(chats(ws)).toBe('a1 a2');
		expect(ws.frameTabs.A).toBe('a2');
	});

	it('puts a tab of the account that is not on screen into the focused chat', () => {
		const ws = activateTab(chatting(), 'a3');
		expect(chats(ws)).toBe('a1 a3');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood');
	});

	it('replaces the other chat past two', () => {
		const ws = openBeside(chatting(), 'a3');
		expect(chats(ws)).toBe('a3 a2');
		expect(ws.activeTabId).toBe('a3');
	});

	it('a jump to a message in the other chat focuses it, never two chats of one channel', () => {
		const ws = frameNavigated(chatting(), 'A', '/channels/g/general/m1');
		expect(ws.activeTabId).toBe('a1');
		expect(chats(ws)).toBe('a1 a2');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood');
	});

	it('navigating to the other chat focuses it and keeps both paths', () => {
		const ws = frameNavigated(chatting(), 'A', '/channels/g/general');
		expect(ws.activeTabId).toBe('a1');
		expect(chats(ws)).toBe('a1 a2');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood');
	});

	it('navigating to a new channel changes the focused chat', () => {
		const ws = frameNavigated(chatting(), 'A', '/channels/g/memes');
		expect(chats(ws)).toBe('a1 a2');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/memes');
	});

	it('closing a chat tab leaves the other chat alone in the window, focused', () => {
		const ws = closeTab(chatting(), 'a2');
		expect(ws.chats).toEqual({});
		expect(ws.activeTabId).toBe('a1');
		expect(ws.frameTabs.A).toBe('a1');
	});

	it('closing a chat keeps its tab', () => {
		const ws = closeChat(chatting(), 'A', 'a2');
		expect(ws.chats).toEqual({});
		expect(ws.activeTabId).toBe('a1');
		expect(ids(ws)).toContain('a2');
	});

	it('takes chat weights and survives a reload', () => {
		let ws = setChatWeights(chatting(), 'A', [3, 1]);
		expect(ws.chats.A.map((chat) => chat.weight)).toEqual([3, 1]);
		ws = restoreWorkspace(JSON.parse(JSON.stringify(ws)), new Set(['A', 'B', 'C']));
		expect(chats(ws)).toBe('a1 a2');
		expect(ws.chats.A.map((chat) => chat.weight)).toEqual([3, 1]);
	});

	it('removing the slot drops its chats', () => {
		expect(removeSlot(chatting(), 'A').chats).toEqual({});
	});
});

describe('chat in a separate window', () => {
	/** Флуд A вынесен: активна личные B, окно A показывает общий. */
	function detached(): Workspace {
		return detachTab(sample(), 'a2');
	}

	it('keeps the tab in the strip and moves the screen to its neighbour', () => {
		const ws = detached();
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
		expect(ws.detached).toBe('a2');
		expect(ws.activeTabId).toBe('b1');
		expect(ws.frameTabs).toEqual({A: 'a1', B: 'b1'});
		expect(ws.recent).not.toContain('a2');
	});

	it('does not activate the detached tab: the shell raises its window', () => {
		const ws = detached();
		expect(activateTab(ws, 'a2')).toBe(ws);
	});

	it('has one window: detaching another tab returns the first to the strip', () => {
		const ws = detachTab(detached(), 'a1');
		expect(ws.detached).toBe('a1');
		expect(ws.frameTabs.A).toBe('a2');
		expect(showSlot(ws, 'A', '/', 'x').activeTabId).toBe('a2');
	});

	it('closing the window keeps an ordinary tab off screen', () => {
		const ws = detachedClosed(detached());
		expect(ws.detached).toBeNull();
		expect(ws.activeTabId).toBe('b1');
		expect(ws.recent).toContain('a2');
	});

	it('restoring puts the chat back on screen', () => {
		const ws = attachDetached(detached());
		expect(ws.detached).toBeNull();
		expect(ws.activeTabId).toBe('a2');
		expect(ws.frameTabs.A).toBe('a2');
	});

	it('closing the detached tab closes the window', () => {
		const ws = closeTab(detached(), 'a2');
		expect(ids(ws)).toEqual(['a1', 'b1']);
		expect(ws.detached).toBeNull();
		expect(ws.activeTabId).toBe('b1');
	});

	it('closing the last tab on screen brings the detached one back', () => {
		let ws = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/channels/g/general', activate: true});
		ws = openTab(ws, {id: 'a2', slotId: 'A', path: '/channels/g/flood', activate: true});
		ws = closeTab(detachTab(ws, 'a2'), 'a1');
		expect(ids(ws)).toEqual(['a2']);
		expect(ws.detached).toBeNull();
		expect(ws.activeTabId).toBe('a2');
	});

	it('detaches only a channel or a conversation, never the only tab', () => {
		const one = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/channels/g/general', activate: true});
		expect(detachTab(one, 'a1')).toBe(one);
		const ws = openTab(three(), {id: 'b2', slotId: 'B', path: '/channels/@me', activate: false});
		expect(detachTab(ws, 'c1')).toBe(ws);
		expect(detachTab(ws, 'b2')).toBe(ws);
	});

	it('detaching a chat beside leaves the other chat alone in the window', () => {
		let ws = openBeside(three(), 'a1', 'left');
		ws = detachTab(ws, 'a1');
		expect(ws.chats).toEqual({});
		expect(ws.activeTabId).toBe('a2');
		expect(ws.frameTabs.A).toBe('a2');
	});

	it('detaching the last tab of an account in a split closes its pane', () => {
		let ws = openBeside(three(), 'b1');
		ws = detachTab(ws, 'b1');
		expect(ws.panes).toEqual([]);
		expect(ws.activeTabId).toBe('a2');
	});

	it('navigating the window to the detached channel brings the chat back', () => {
		const ws = frameNavigated(detached(), 'A', '/channels/g/flood/m1');
		expect(ws.detached).toBeNull();
		expect(ws.frameTabs.A).toBe('a2');
		expect(ws.tabs.find((tab) => tab.id === 'a2')?.path).toBe('/channels/g/flood/m1');
	});

	it('showing an account whose only tab is detached brings it back', () => {
		let ws = openTab(EMPTY_WORKSPACE, {id: 'a1', slotId: 'A', path: '/channels/g/general', activate: true});
		ws = openTab(ws, {id: 'b1', slotId: 'B', path: '/channels/@me/dm', activate: true});
		ws = showSlot(detachTab(ws, 'a1'), 'A', '/', 'x');
		expect(ws.detached).toBeNull();
		expect(ws.activeTabId).toBe('a1');
	});

	it('"open beside" on the detached tab brings it back beside', () => {
		const ws = openBeside(detachTab(three(), 'a1'), 'a1');
		expect(ws.detached).toBeNull();
		expect(displayedChats(ws, 'A').map((tab) => tab.id)).toEqual(['a2', 'a1']);
		expect(ws.activeTabId).toBe('a1');
	});

	it('does not survive a reload (R188)', () => {
		const ws = restoreWorkspace(JSON.parse(JSON.stringify(detached())), new Set(['A', 'B']));
		expect(ws.detached).toBeNull();
		expect(ids(ws)).toEqual(['a1', 'b1', 'a2']);
	});
});
