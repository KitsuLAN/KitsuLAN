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
	const posts = [], dialogs = [], checks = [], joins = [], notices = [], cameras = [];
	const channel = {isGroupDM: () => group, recipientIds: group ? ['me', 'a', 'b'] : ['a']};
	const runtime = observable({
		connected: false, channelId: null,
		withEngine: (_, start) => start({connectToVoiceChannel: (_, id, options) => {
			joins.push(id);
			cameras.push(options?.startWithCamera);
		}}),
	});
	const deps = {
		ResettableStates: {ResettableStates: {register() {}}},
		AppLogger: {Logger: class {error(_, error) { throw error; }}},
		Channels: {getChannel: () => channel},
		Users: {getCurrentUser: () => ({id: 'me'}), getUser: () => null},
		VoiceRuntime: runtime,
		CallState: {clearPendingRinging() {}, getCall: () => ({ringing: ['b']})},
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
		posts, dialogs, checks, joins, notices, cameras,
		join: kind => deps.CallCommands.joinCall('dm', kind),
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
			assert.deepEqual(f.cameras, [kind === 'video']);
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
		assert.deepEqual(f.cameras, [true]);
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

test('incoming call layout switches with viewport and keeps the card in bounds', () => {
	const geometry = load('../ui/floating_pane/FloatingPaneMath.ts', {});
	const placement = load('components/IncomingCallPlacement.ts', {floating_pane: geometry});
	const wide = {width: 1280, height: 720};
	assert.equal(placement.resolveIncomingCallMode(wide, false), 'free');
	assert.equal(placement.resolveIncomingCallMode({...wide, height: 719}, false), 'snap');
	assert.equal(placement.resolveIncomingCallMode({...wide, width: 1279}, false), 'snap');
	assert.equal(placement.resolveIncomingCallMode(wide, true), 'banner');
	const bounds = geometry.getBoundsForSize(wide, {width: 384, height: 117}, 16, 36);
	assert.deepEqual(geometry.clampPoint({x: 1500, y: -1}, bounds), {x: 880, y: 52});
	assert.equal(placement.pickAnchorForRelease({x: 878, y: 580}, {x: 0, y: 0}, bounds), 'bottom-right');
});

test('withdrawing the last card cannot redirect shortcuts away from its successor', () => {
	const presented = load('state/PresentedIncomingCall.ts', {}).default;
	presented.present('a');
	presented.present('b');
	presented.withdraw('a');
	assert.equal(presented.channelId, 'b');
	presented.withdraw('b');
	assert.equal(presented.channelId, null);
});

test('silent incoming call preference still suppresses and stops ringing', () => {
	const {resolveIncomingRingCommand} = load('components/IncomingCallManagerStateMachine.ts', {
		UserConstants: {IncomingCallFlags: {SILENT_EVERYONE: 8}},
	});
	const signals = {shouldPlayIncomingRing: true, ringSoundEnabled: true, ringActive: false, flags: 8};
	assert.equal(resolveIncomingRingCommand(signals), 'none');
	assert.equal(resolveIncomingRingCommand({...signals, ringActive: true}), 'stop');
	assert.equal(resolveIncomingRingCommand({...signals, flags: 0}), 'start');
});

test('only explicit video joins request a camera, ordinary answers stay audio-only', () => {
	const f = fixture();
	f.join('video');
	f.join();
	f.join('voice');
	assert.deepEqual(f.cameras, [true, false, false]);
	assert.deepEqual(f.posts, []);
});

test('confirmed video starts request camera, cancellation never does', async () => {
	const f = fixture();
	await f.click('video', false);
	assert.deepEqual(f.cameras, []);
	await f.dialogs[0].props.onPrimary();
	assert.deepEqual(f.cameras, [true]);
});

for (const guildId of [null, 'guild']) {
	test(`viewer can hide other previews independently of local and watched shares (guild=${guildId})`, () => {
		const {isScreenShareVisible, getStreamKey} = load('components/StreamKeys.ts', {AppConstants: {ME: '@me'}});
		const options = {
			guildId, channelId: 'call', localConnectionId: 'local',
			viewerStreamKeys: [getStreamKey(guildId, 'call', 'watching'), getStreamKey(guildId, 'other', 'remote')],
			showScreenSharePreviews: false, showMyOwnScreenShare: true,
		};
		const tracks = ['local', 'watching', 'remote'];
		const visible = overrides => tracks.filter(id => isScreenShareVisible(id, {...options, ...overrides}));
		assert.deepEqual(visible({}), ['local', 'watching']);
		assert.deepEqual(visible({showMyOwnScreenShare: false}), ['watching']);
		assert.deepEqual(visible({showScreenSharePreviews: true, showMyOwnScreenShare: false}), ['watching', 'remote']);
		assert.deepEqual(visible({showScreenSharePreviews: true}), tracks);
		assert.deepEqual(visible({viewerStreamKeys: []}), ['local']);
		assert.deepEqual(visible({localConnectionId: null}), ['watching']);
		assert.equal(isScreenShareVisible('', options), false);
	});
}

test('voice token failure reports a failed join without prompting an idle or connected session', () => {
	const GatewayConstants = load('../../../../packages/constants/src/GatewayConstants.ts', {});
	const voice = load('engine/MediaEngineFacadeStateMachine.ts', {GatewayConstants});
	const snapshot = voice.createMediaEngineFacadeSnapshot();
	const decide = (connecting, connected) => voice.selectMediaEngineGatewayErrorDecision(snapshot, {
		code: GatewayConstants.GatewayErrorCodes.VOICE_TOKEN_FAILED,
		connecting,
		connected,
	});
	const joining = decide(true, false);
	assert.equal(joining.abortConnection, true);
	assert.equal(joining.toast, 'connection-failed');
	assert.equal(decide(false, false).toast, null);
	assert.equal(decide(false, true).toast, null);
	assert.equal(decide(true, true).toast, null);
});
