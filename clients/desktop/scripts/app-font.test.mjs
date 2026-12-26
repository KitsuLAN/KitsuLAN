// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {transformSync} from 'esbuild';
import {makeAutoObservable, reaction} from 'mobx';

const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8');
const {code} = transformSync(read('src/features/theme/state/AppFont.ts'), {loader: 'ts', format: 'cjs'});
const theme = read('inline_scripts/theme.js');
const key = 'fluxer:appearance:app-font-preboot';

async function fixture(platform, {legacy, saved, mirror} = {}) {
	let ready;
	const appStorage = new Map(legacy === undefined ? [] : [['WindowsFont', {useFluxerSans: legacy}]]);
	const deps = {
		AppStorageKeys: {AppStorageKey: {APP_FONT: 'AppFont', WINDOWS_FONT_LEGACY: 'WindowsFont'}},
		PersistentStorage: {getJSON: (name) => appStorage.get(name), removeItem: (name) => appStorage.delete(name)},
		StoreInitialization: {initializeStore: (_, init) => {ready = init()}},
		MobXPersistence: {
			makePersistent: async (store, name, props, options) => {
				assert.equal(name, 'AppFont');
				assert.deepEqual(props, ['choice']);
				assert.equal(options.syncAcrossTabs, true);
				if (saved) store.choice = saved;
			},
		},
		NativeUtils: {getNativePlatformSync: () => platform},
		PrebootMirror: {
			APP_FONT_PREBOOT_MIRROR_STORAGE_KEY: key,
			readRawStorageItem: () => mirror,
			writeRawStorageItem: (name, value) => {assert.equal(name, key); mirror = value},
		},
		mobx: {makeAutoObservable, reaction},
	};
	const mod = {};
	new Function('module', 'require', code)(mod, (path) => deps[path.split('/').pop()]);
	await ready;
	assert.equal(appStorage.has('WindowsFont'), false);
	return {state: mod.exports.default, mirror: () => mirror};
}

test('Windows uses the system font by default and retains an explicit legacy opt-in to Fluxer Sans', async () => {
	for (const legacy of [undefined, false, true]) {
		const {state, mirror} = await fixture('windows', {legacy});
		assert.equal(state.usesSystemFont, !legacy);
		assert.equal(mirror(), legacy ? 'fluxer_sans' : 'system');
	}
});

test('saved choice takes precedence over legacy preference and startup mirror', async () => {
	const {state, mirror} = await fixture('windows', {legacy: true, saved: 'system', mirror: 'fluxer_sans'});
	assert.equal(state.font, 'system');
	assert.equal(mirror(), 'system');
	state.setFont('fluxer_sans');
	assert.equal(mirror(), 'fluxer_sans');
});

test('non-Windows clients can opt in and ignore invalid cached values', async () => {
	for (const platform of ['macos', 'linux', 'unknown']) {
		const {state, mirror} = await fixture(platform, {mirror: 'invalid'});
		assert.equal(state.font, 'fluxer_sans');
		state.setFont('system');
		assert.equal(mirror(), 'system');
	}
});

test('shell paints the startup choice and follows changes from account frames', () => {
	for (const [platform, choice, expected] of [['Win32', null, true], ['Win32', 'fluxer_sans', false],
		['MacIntel', 'system', true], ['Linux', null, false]]) {
		const classes = new Set();
		const root = {classList: {toggle(name, on) {if (on) classes.add(name); else classes.delete(name)}}};
		const win = new EventTarget();
		win.top = win;
		const storage = {getItem: (name) => name === key ? choice : null};
		new Function('document', 'window', 'navigator', 'localStorage', theme)(
			{documentElement: root, hasFocus: () => false}, win, {platform}, storage,
		);
		assert.equal(classes.has('system-font'), expected);
		for (const newValue of ['system', 'fluxer_sans']) {
			win.dispatchEvent(Object.assign(new Event('storage'), {key, newValue}));
			assert.equal(classes.has('system-font'), newValue === 'system');
		}
	}
});
