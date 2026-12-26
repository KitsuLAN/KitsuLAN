// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import test from 'node:test';
import {transformSync} from 'esbuild';
import {observable, runInAction} from 'mobx';

// Exercise the real call dialog, pending MobX reaction and initiator state without
// starting the desktop shell. Replace the platform and transport at import time.
const require = createRequire(import.meta.url);
function load(file, dependencies) {
	const source = readFileSync(new URL('../src/features/voice/' + file, import.meta.url), 'utf8');
	const {code} = transformSync(source, {loader: 'tsx', jsx: 'automatic', format: 'cjs'});
	const mod = {exports: {}};
	const resolve = (path) => path.startsWith('@') || path === 'react'
		? dependencies[path.split('/').pop()] ?? {}
		: require(path);
	new Function('module', 'require', code)(mod, resolve);
	return mod.exports;
}

function fixture({group = false, confirm = true, ringable = true, selection} = {}) {
	const posts = [], dialogs = [], checks = [], joins = [], notices = [];
	const channel = {isGroupDM: () => group, recipientIds: group ? ['me', 'a', 'b'] : ['a']};
	const runtime = observable({
		connected: false, channelId: null,
		withEngine: (_, start) => start({connectToVoiceChannel: (_, id) => joins.push(id)}),
	});
	const deps = {
		ResettableStates: {ResettableStates: {register() {}}},
		AppLogger: {Logger: class {error(_, error) { throw error; }}},
		Channels: {getChannel: () => channel},
		Users: {getCurrentUser: () => ({id: 'me'}), getUser: () => null},
		VoiceRuntime: runtime,
		CallState: {getCall: () => ({ringing: ['b']})},
		Sound: {stopIncomingRing() {}},
		Endpoints: {Endpoints: {CHANNEL_CALL: id => id, CHANNEL_CALL_RING: () => 'ring', CHANNEL_CALL_STOP_RINGING: () => 'stop'}},
		RestTransport: {http: {
			get: async id => { checks.push(id); return {body: {ringable}}; },
			post: async (route, {body}) => posts.push([route, body.recipients]),
		}},
		Accessibility: {confirmBeforeStartingCalls: confirm},
		VoiceP2pConsent: {revoke() {}},
		ModalCommands: {modal: render => render, push: render => dialogs.push(render())},
		ToastCommands: {createToast: notice => notices.push(notice)},
		macro: {msg: value => value},
		react: {useState: ids => [selection ?? ids]},
	};
	deps.CallInitiator = load('state/CallInitiator.ts', deps).default;
	deps.CallCommands = load('commands/CallCommands.ts', deps);
	const utils = load('utils/CallUtils.tsx', deps);
	return {
		posts, dialogs, checks, joins, notices,
		click: (kind, shiftKey) => utils.requestStartCall({_: x => x, locale: 'ru'}, 'dm',
			utils.getCallStartRequestOptions({shiftKey}, {kind})),
		connect: () => runInAction(() => {runtime.channelId = 'dm'; runtime.connected = true;}),
		leave: () => deps.CallCommands.leaveCall('dm'),
	};
}

for (const group of [false, true]) {
	for (const kind of ['voice', 'video']) {
		test(`Shift-click ${kind}, group=${group} checks access and joins without ringing`, async () => {
			const f = fixture({group});
			await f.click(kind, true);
			assert.deepEqual(f.checks, ['dm']);
			assert.deepEqual(f.joins, ['dm']);
			assert.equal(f.dialogs.length, 0);
			assert.equal(f.notices.length, 1);
			f.connect();
			await f.leave();
			assert.deepEqual(f.posts, []);
		});
	}
	test(`ordinary start, group=${group} rings only after confirmation and connection`, async () => {
		const f = fixture({group});
		await f.click('voice', false);
		assert.deepEqual(f.joins, []);
		const dialog = f.dialogs[0];
		await (group ? dialog.type(dialog.props) : dialog).props.onPrimary();
		assert.deepEqual(f.posts, []);
		f.connect();
		assert.deepEqual(f.posts, [['ring', group ? ['a', 'b'] : ['a']]]);
	});
}

test('denied silent call never joins or announces success', async () => {
	const f = fixture({ringable: false});
	await f.click('video', true);
	assert.equal(f.dialogs.length, 1);
	assert.deepEqual(f.joins, []);
	assert.deepEqual(f.notices, []);
});

test('quiet start cancels an earlier pending ring even when confirmation is disabled', async () => {
	const f = fixture({confirm: false});
	await f.click('voice', false);
	await f.click('voice', true);
	assert.equal(f.joins.length, 2);
	f.connect();
	assert.deepEqual(f.posts, []);
});

test('group confirmation respects a subset and the manual quiet option', async () => {
	for (const selection of [['b'], []]) {
		const f = fixture({group: true, selection});
		await f.click('video', false);
		const dialog = f.dialogs[0];
		await dialog.type(dialog.props).props.onPrimary();
		f.connect();
		assert.deepEqual(f.posts, selection.length ? [['ring', ['b']]] : []);
	}
});

test('Shift already required by the call shortcut does not make the call quiet', () => {
	const handlers = new Map();
	const starts = [];
	const combo = {shift: true};
	const {registerDefaultKeybindHandlers} = load('../app/keybindings/keybind_manager/handlers/defaultHandlers.ts', {
		accountHandlers: {registerAccountKeybindHandlers() {}},
		Capabilities: {KitsulanCapabilities: {voice: true}},
		Channels: {getChannel: () => ({})},
		Users: {getCurrentUser: () => ({})},
		CallButtonBlock: {resolveCallButtonBlock: () => ({block: 'none'}), CallButtonBlocks: {}},
		InputKeybind: {getByAction: () => ({combo})},
		CallUtils: {requestStartCall: (_, id, opts) => starts.push([id, opts.silent])},
	});
	registerDefaultKeybindHandlers({currentChannelId: 'dm', register: (id, fn) => handlers.set(id, fn)}, {});
	const press = handlers.get('voice_start_dm_call');
	press({type: 'press', shiftKey: true});
	combo.shift = false;
	press({type: 'press', shiftKey: true});
	press({type: 'press', shiftKey: false});
	assert.deepEqual(starts, [['dm', false], ['dm', true], ['dm', false]]);
});
