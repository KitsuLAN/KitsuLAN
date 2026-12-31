// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {registerHooks} from 'node:module';
import test from 'node:test';

// Keep the production frame and shell stores. Substitute only WebView and IPC boundaries.
const mocks = new Map([
	['@app/kitsulan/shell/ShellShortcuts', 'export const nativeShell = true;'],
	['@tauri-apps/api/core', 'export class Channel {} export const invoke = (...args) => globalThis.ipc(...args);'],
	['@app/kitsulan/shell/FrameLink', `
		export const frameBinding = {nativeReleases: true};
		export const onShellMessage = listener => {
			globalThis.receive = listener;
			return () => {globalThis.receive = null;};
		};
		export const postToShell = message => globalThis.post(message);
	`],
]);
const hooks = registerHooks({
	resolve(specifier, context, next) {
		if (!mocks.has(specifier)) return next(specifier, context);
		return {url: 'data:text/javascript,' + encodeURIComponent(mocks.get(specifier)), shortCircuit: true};
	},
});
const {default: shell} = await import('../src/kitsulan/shell/ShellReleases.ts');
globalThis.window = new EventTarget();
globalThis.localStorage = {getItem: () => null, setItem: () => {}};
const {default: downloads} = await import('../src/kitsulan/downloads/ReleaseDownloads.ts');
hooks.deregister();

test('native transfer requires opt-in and only its owner receives progress or can cancel', async () => {
	const file = {hash: '1'.repeat(64), size: 12, name: 'mod', base: 'https://files.test', ru: true};
	const calls = [];
	let finish;
	globalThis.ipc = (cmd, args) => {
		calls.push({cmd, args});
		return cmd === 'download_release' ? new Promise((resolve) => {finish = resolve;}) : Promise.resolve();
	};
	globalThis.post = (message) => shell.receive('a', message, (slot, reply) => {
		assert.equal(slot, 'a');
		globalThis.receive(reply);
	}, true);
	assert.equal(downloads.mode, 'standard');
	assert.equal(await downloads.start(file), 'failed');
	shell.receive('b', {...file, type: 'download-release', id: 'hidden'}, (_, reply) => assert.equal(reply.result, 'failed'), false);
	assert.equal(calls.length, 0);
	downloads.select('auto');
	const result = downloads.start(file);
	const {id, input, progress} = calls[0].args;
	assert.deepEqual(input, {...file, update: true});
	assert.equal(await downloads.start(file), 'busy');
	progress.onmessage(7);
	assert.equal(downloads.active.done, 7);
	shell.receive('b', {type: 'cancel-release', id}, assert.fail, true);
	assert.equal(calls.length, 1);
	downloads.cancel();
	assert.deepEqual(calls[1], {cmd: 'cancel_release', args: {id, keepPartial: false}});
	finish('cancelled');
	assert.equal(await result, 'cancelled');
	assert.equal(downloads.active, null);
	assert.equal(globalThis.receive, null);
	const interrupted = downloads.start(file);
	window.dispatchEvent(new Event('pagehide'));
	assert.deepEqual(calls[3], {cmd: 'cancel_release', args: {id: calls[2].args.id, keepPartial: true}});
	finish('cancelled');
	assert.equal(await interrupted, 'cancelled');
});

test('completion releases the slot before a follow-up download starts', async () => {
	const file = {hash: '2'.repeat(64), size: 12, name: 'mod', base: 'https://files.test', ru: true};
	globalThis.post = (message) => shell.receive('a', message, (_, reply) => globalThis.receive(reply), true);
	globalThis.ipc = async (_, {progress, input}) => {
		progress.onmessage(file.size);
		return input.update ? 'patch' : 'full';
	};
	for (const mode of ['auto', 'full', 'auto']) {
		downloads.select(mode);
		assert.equal(await downloads.start(file), mode === 'auto' ? 'patch' : 'full');
		assert.equal(downloads.active, null);
	}
});
