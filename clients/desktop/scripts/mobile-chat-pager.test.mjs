// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {transformSync} from 'esbuild';

const source = readFileSync(new URL('../src/features/app/components/layout/MobileChatPager.tsx', import.meta.url), 'utf8');
const {code} = transformSync(source, {loader: 'tsx', format: 'cjs'});

// Dispatch touch events to the real hook. Simulate scroll snapping by setting scrollLeft
// explicitly; native scrolling and animation are checked separately in a mobile viewport.
function fixture({chat = false, direction = 'ltr', channel = '42'} = {}) {
	class Box extends EventTarget {
		clientWidth = 390;
		dataset = {};
		style = {};
		matches() {return false}
		contains(node) {return node === this}
	}
	const layout = new Box(), pager = new Box(), slot = new Box();
	const win = Object.assign(new EventTarget(), {innerWidth: 390});
	const doc = Object.assign(new EventTarget(), {getSelection: () => null});
	const events = [], effects = [];
	let initial = true;
	const dependencies = {
		AppConstants: {ME: '@me', FAVORITES_GUILD_ID: '@favorites'},
		Accessibility: {useReducedMotion: true},
		Platform: {Platform: {isPWA: false}},
		SelectedChannel: {getNavigableSelectedChannelId: () => channel},
		Channels: {getChannel: (id) => id === '42' ? {id} : null},
		NavigationCommands: {selectChannel: (...args) => events.push(args)},
		react: {
			useState(value) {
				const result = initial ? pager : value;
				initial = false;
				return [result, () => {}];
			},
			useRef: (current) => ({current}),
			useLayoutEffect: (fn) => effects.push(fn),
			useEffect: (fn) => effects.push(fn),
		},
	};
	class Observer {observe() {} disconnect() {}}
	const mod = {};
	const env = {
		window: win, document: doc, HTMLElement: Box, Element: Box,
		getComputedStyle: () => ({direction, overflowX: 'auto'}),
		ResizeObserver: Observer, MutationObserver: Observer,
		setTimeout: () => 1,
	};
	new Function('module', 'require', ...Object.keys(env), code)(
		mod, (name) => dependencies[name.split('/').pop()], ...Object.values(env),
	);
	const {parseMobilePaneRoute, useMobileChatPager} = mod.exports;
	const refs = useMobileChatPager({current: layout}, {scope: '@me', chat});
	refs.slotRef.current = slot;
	for (const run of effects) run();
	function touch(target, type, clientX, clientY = 350) {
		const point = {identifier: 1, clientX, clientY};
		const touches = type === 'touchend' || type === 'touchcancel' ? [] : [point];
		target.dispatchEvent(Object.assign(new Event(type), {touches, changedTouches: [point]}));
	}
	function drag(start, delta, dy = 0, cancel = false) {
		touch(layout, 'touchstart', start);
		touch(win, 'touchmove', start + delta / 4, 350 + dy / 4);
		touch(win, 'touchmove', start + delta, 350 + dy);
		touch(win, cancel ? 'touchcancel' : 'touchend', start + delta);
	}
	return {parseMobilePaneRoute, events, pager, touch, drag};
}

test('pane routes exclude unrelated pages and guild member management', () => {
	const {parseMobilePaneRoute: route} = fixture();
	assert.deepEqual(route('/channels/@me'), {scope: '@me', chat: false});
	assert.deepEqual(route('/channels/12/34/56'), {scope: '12', chat: true});
	assert.deepEqual(route('/channels/@favorites/34'), {scope: '@favorites', chat: true});
	for (const path of ['/channels/@other', '/channels/12/members', '/settings']) assert.equal(route(path), null);
});

test('return to last chat respects direction, browser edge, cancellation and vertical scrolling', () => {
	for (const direction of ['ltr', 'rtl']) {
		const {drag, events} = fixture({direction});
		const sign = direction === 'ltr' ? 1 : -1;
		const start = sign === 1 ? 345 : 45;
		drag(sign === 1 ? 386 : 4, -300 * sign);
		drag(start, -300 * sign, 0, true);
		drag(start, -300 * sign, 400);
		drag(390 - start, 300 * sign);
		assert.deepEqual(events, []);
		drag(start, -300 * sign);
		assert.deepEqual(events, [['@me', '42']]);
	}
});

test('missing or deleted chat is not reopened', () => {
	for (const channel of [null, 'deleted']) {
		const {drag, events} = fixture({channel});
		drag(345, -300);
		assert.deepEqual(events, []);
	}
});

test('edge and nested scroller locks end with the gesture, scroll snap returns only once', () => {
	const {pager, touch, events} = fixture({chat: true});
	assert.equal(pager.scrollLeft, 390);
	for (const x of [4, 150]) {
		pager.scrollWidth = x === 4 ? 390 : 800;
		touch(pager, 'touchstart', x);
		assert.equal(pager.dataset.locked, 'true');
		touch(pager, 'touchend', x + 120);
		assert.equal(pager.dataset.locked, undefined);
	}
	pager.dispatchEvent(new Event('scrollend'));
	assert.deepEqual(events, []);
	pager.scrollLeft = 0;
	pager.dispatchEvent(new Event('scrollend'));
	pager.dispatchEvent(new Event('scrollend'));
	assert.deepEqual(events, [['@me']]);
});
