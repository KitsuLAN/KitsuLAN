// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {transformSync} from 'esbuild';

const source = readFileSync(new URL('../src/features/channel/components/NewMessageAnnouncer.tsx', import.meta.url), 'utf8');
const {code} = transformSync(source, {loader: 'tsx', jsx: 'automatic', format: 'cjs'});
const message = (id, fields) => ({id: String(id), author: {id: 'other'}, content: 'hello', ...fields});

// Step the component through committed renders and flush its timer without wall-clock waits.
function fixture() {
	const rows = [], refs = [], effects = [], output = [];
	let index, pending;
	const messages = {ready: true, last: () => rows.at(-1), toArray: () => rows};
	const i18n = {_: (descriptor, args) => args ?? descriptor};
	const dependencies = {
		Accessibility: {screenReaderAnnounceNewMessages: true},
		MessagingMessages: {getMessages: () => messages},
		Users: {currentUserId: 'self'},
		NicknameUtils: {getNickname: (user) => user.id},
		MessageNotificationPreview: {buildMessageNotificationBody: (row) => row.content},
		NotificationFlags: {NOTIFICATION_NSFW: 1 << 26},
		GuildMatureContentAgree: {isGatedContent: () => false},
		CommonMessageDescriptors: {HIDDEN_SPOILER_DESCRIPTOR: 'hidden'},
		SnowflakeUtils: {compare: (a, b) => Number(a) - Number(b)},
		'mobx-react-lite': {observer: (component) => component},
		macro: {msg: (descriptor) => descriptor, useLingui: () => ({i18n})},
		'jsx-runtime': {jsx: () => null},
		react: {
			useState: () => ['', (value) => {if (value) output.push(value)}],
			useRef: (current) => refs[index++] ??= {current},
			useEffect: (run, deps) => {
				const slot = index++;
				const prev = effects[slot];
				if (prev && deps.every((d, i) => d === prev.deps[i])) return;
				prev?.cleanup?.();
				effects[slot] = {deps, cleanup: run()};
			},
		},
	};
	const clock = {setTimeout(fn) {pending = fn; return 1}, clearTimeout() {pending = null}};
	const mod = {};
	new Function('module', 'require', 'window', code)(mod, (path) => dependencies[path.split('/').pop()] ?? {}, clock);
	const channel = {id: 'chat'};
	return {
		rows, messages, output,
		render(following = true) {index = 0; mod.exports.NewMessageAnnouncer({channel, following})},
		flush() {const fn = pending; pending = null; fn?.()},
	};
}

test('first arrival in an empty chat is announced, initial history and own messages are silent', () => {
	const f = fixture();
	f.render();
	f.rows.push(message(1));
	f.render();
	f.flush();
	assert.deepEqual(f.output, [{authorName: 'other', messageText: 'hello'}]);
	const g = fixture();
	g.messages.ready = false;
	g.render();
	g.rows.push(message(1));
	g.messages.ready = true;
	g.render();
	g.rows.push(message(2, {author: {id: 'self'}}), message(3, {blocked: true}));
	g.render();
	g.flush();
	assert.deepEqual(g.output, []);
});

test('burst uses current versions and omits deleted and newly blocked messages', () => {
	const f = fixture();
	f.render();
	f.rows.push(message(1), message(2), message(3), message(4));
	f.render();
	f.rows.pop();
	f.rows[2].blocked = true;
	f.rows[1] = message(2, {flags: 1 << 26});
	f.render();
	f.flush();
	assert.deepEqual(f.output, [{count: 2, authorName: 'other', messageText: 'hidden'}]);
});

test('leaving the live view cancels queued speech and returning skips the backlog', () => {
	const f = fixture();
	f.render();
	f.rows.push(message(1));
	f.render();
	f.render(false);
	f.rows.push(message(2));
	f.render();
	f.flush();
	assert.deepEqual(f.output, []);
	for (const fields of [{content: '||secret||'}, {messageSnapshots: [{}]}]) {
		f.rows.push(message(f.rows.length + 1, fields));
		f.render();
		f.flush();
	}
	assert.deepEqual(f.output.map((item) => item.messageText), ['hidden', 'hidden']);
});
