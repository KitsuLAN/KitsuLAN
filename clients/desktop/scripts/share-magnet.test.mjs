// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {shareMagnet} from '../src/kitsulan/torrents/ShareMagnet.ts';

const v1 = 'a'.repeat(40);
const v2 = 'b'.repeat(64);

test('copy emits only canonical v1, v2 or hybrid topics', () => {
	assert.equal(shareMagnet({v1, v2: null}), `magnet:?xt=urn:btih:${v1}`);
	assert.equal(shareMagnet({v1: null, v2}), `magnet:?xt=urn:btmh:1220${v2}`);
	assert.equal(
		shareMagnet({v1, v2, name: 'secret', attachment: 'private', announceUrl: 'https://tracker/swarm/pass/announce'}),
		`magnet:?xt=urn:btih:${v1}&xt=urn:btmh:1220${v2}`,
	);
});

test('missing or malformed topics cannot inject tracker parameters', () => {
	assert.equal(shareMagnet({v1: null, v2: null}), null);
	assert.equal(shareMagnet({v1: v1 + '&tr=secret', v2: v2 + '%26ws=secret'}), null);
	assert.equal(shareMagnet({v1: v1.slice(1), v2}), `magnet:?xt=urn:btmh:1220${v2}`);
});
