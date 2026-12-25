// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {participation} from '../src/kitsulan/torrents/Participation.ts';

const session = () => ({token: 'session', endpoint: 'https://example.test'});

test('opening or cancelling issues nothing, each new attachment defaults to server', async () => {
	const calls = [];
	const open = () => participation(session, async () => { calls.push('direct'); }, () => { calls.push('server'); });
	open();
	assert.deepEqual(calls, []);
	await open().confirm('direct');
	const next = open();
	assert.equal(next.initial, 'server');
	await next.confirm(next.initial);
	assert.deepEqual(calls, ['direct', 'server']);
});

test('external torrents have no server copy, a failed server download never starts P2P', async () => {
	const direct = async () => assert.fail('unexpected export');
	const external = participation(session, direct);
	assert.equal(external.hasServer, false);
	assert.equal(await external.confirm('server'), false);
	await assert.rejects(participation(session, direct, async () => { throw Error('offline'); }).confirm('server'));
});

test('a different account, instance or logout invalidates consent, including in-flight export', async () => {
	for (const change of [{token: null}, {token: 'other'}, {endpoint: 'https://other.test'}]) {
		const state = session();
		let issued = 0;
		const choice = participation(() => state, async (current) => {
			issued++;
			Object.assign(state, change);
			assert.equal(current(), false);
		});
		assert.equal(await choice.confirm('direct'), false);
		assert.equal(await choice.confirm('direct'), false);
		assert.equal(issued, 1);
	}
});
