// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {exportFile} from '../src/kitsulan/auth/ExportFile.ts';

test('account with no messages produces a valid JSON file', async () => {
	const file = await exportFile(async () => ({accountJson: '{"profile":{}}', messagesJson: '[]', nextCursor: ''}),
		() => {}, new AbortController().signal);
	assert.deepEqual(JSON.parse(await file.text()), {profile: {}, messages: []});
});

test('pages retain IDs, escaped text and order', async () => {
	const id = '129099368341962752';
	const messages = [{id, content: 'hello, "world"\n]'}, {id: '2', content: 'привет'}];
	const progress = [];
	const file = await exportFile(async (cursor) => cursor ?
		{accountJson: '', messagesJson: JSON.stringify(messages.slice(1)), nextCursor: ''} :
		{accountJson: JSON.stringify({profile: {id}}), messagesJson: JSON.stringify(messages.slice(0, 1)), nextCursor: 'next'},
		(n) => progress.push(n), new AbortController().signal);
	assert.deepEqual(JSON.parse(await file.text()), {profile: {id}, messages});
	assert.deepEqual(progress, [1, 2]);
});

test('cancellation discards a partial export', async () => {
	const stop = new AbortController();
	await assert.rejects(exportFile(async () => {
		stop.abort();
		return {accountJson: '{}', messagesJson: '[]', nextCursor: 'next'};
	}, assert.fail, stop.signal), {name: 'AbortError'});
});
