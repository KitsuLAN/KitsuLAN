// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {watchBanList} from '../src/features/guild/components/modals/guild_tabs/BanListRefresh.ts';

test('poll while visible, refresh on return, stop on leaving settings', async (t) => {
	t.mock.timers.enable({apis: ['setTimeout']});
	const page = new EventTarget();
	const rows = [];
	let count = 0;
	const watcher = watchBanList(page, async () => ++count, (value) => rows.push(value), assert.fail);
	await Promise.resolve();
	t.mock.timers.tick(10000);
	await Promise.resolve();
	page.hidden = true;
	page.dispatchEvent(new Event('visibilitychange'));
	t.mock.timers.tick(60000);
	assert.equal(count, 2);
	page.hidden = false;
	page.dispatchEvent(new Event('visibilitychange'));
	await Promise.resolve();
	watcher.stop();
	page.dispatchEvent(new Event('visibilitychange'));
	t.mock.timers.tick(60000);
	assert.equal(count, 3);
	assert.deepEqual(rows, [1, 2, 3]);
});

test('a concurrent unban supersedes a pending response and disposal ignores late results', async () => {
	const requests = [];
	const rows = [];
	const watcher = watchBanList(
		new EventTarget(),
		() => new Promise((resolve) => requests.push(resolve)),
		(value) => rows.push(value),
		assert.fail,
	);
	watcher.refresh();
	watcher.refresh();
	assert.equal(requests.length, 1);
	requests[0](['revoked']);
	await Promise.resolve();
	assert.equal(requests.length, 2);
	requests[1]([]);
	await Promise.resolve();
	assert.deepEqual(rows, [[]]);
	watcher.refresh();
	watcher.stop();
	requests[2](['late']);
	await Promise.resolve();
	assert.deepEqual(rows, [[]]);
});
