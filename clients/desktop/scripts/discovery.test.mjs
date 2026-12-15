// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {rememberSso, ssoProviders} from '../src/kitsulan/instance/InstanceSso.ts';
import {orderedTargets, parseAddress, resolveInstance, ServiceDisabled, wellKnown} from '../src/kitsulan/instance/ResolveInstance.ts';

const play = parseAddress('Play.Test');
const signal = new AbortController().signal;
const record = (host, priority = 0, weight = 1, port = 443) => ({host, priority, weight, port});

test('only bare names trigger discovery', async () => {
	assert.deepEqual(play, {domain: 'play.test', base: 'https://play.test'});
	assert.equal(parseAddress('тест.рф').domain, 'xn--e1aybc.xn--p1ai');
	for (const bad of ['ftp://play.test', 'https:///play.test', 'x@y', 'x?y', 'x#y', 'x:0', '/x', 'x:', 'https://x:65536']) {
		assert.equal(parseAddress(bad), null, bad);
	}
	for (const direct of ['localhost', '192.168.1.1', '[::1]', 'play.test:443', 'play.test/chat', 'http://games:8080', 'https://play.test']) {
		const input = parseAddress(direct);
		assert.equal(input.domain, null);
		const result = await resolveInstance(input, signal, async (url) => url, assert.fail, assert.fail);
		assert.equal(result.info, input.base);
		assert.equal(result.source, 'direct');
	}
});

test('priority precedes weight, only valid unique HTTPS destinations are tried', () => {
	const records = [record('backup.test.', 2), record('a.test'), record('b.test', 0, 5, 8443),
		record('a.test.', 1), record('invalid@x'), record('invalid.test', 0, 1, 0), record('127.0.0.1')];
	assert.deepEqual(orderedTargets(records, () => 0.9), ['https://b.test:8443', 'https://a.test', 'https://backup.test']);
	assert.equal(orderedTargets(records, () => 0)[0], 'https://a.test');
	assert.equal(orderedTargets(Array.from({length: 10}, (_, i) => record('s' + i + '.test', 0, 0))).length, 6);
});

test('SRV fallback stops at a responsive backup', async () => {
	const calls = [];
	const found = await resolveInstance(play, signal, async (url) => {
		calls.push(url);
		if (calls.length === 1) throw Error();
		return true;
	}, async (name) => name === 'play.test' ? [record('a.test'), record('b.test', 1)] : [], assert.fail);
	assert.deepEqual(calls, ['https://a.test', 'https://b.test']);
	assert.equal(found.source, 'srv');
});

test('a single dot disables service', async () => {
	await assert.rejects(resolveInstance(play, signal, assert.fail, async () => [record('.')], assert.fail), ServiceDisabled);
});

test('DNS failure, delegated HTTPS and direct fallback without retries', async () => {
	const found = await resolveInstance(play, signal, async () => true, async () => {throw Error();}, async () => 'https://b.test');
	assert.equal(found.source, 'well-known');
	const calls = [];
	const direct = await resolveInstance(play, signal, async (url) => {
		calls.push(url);
		if (url !== play.base) throw Error();
	}, async () => [record('a.test')], async () => 'https://a.test');
	assert.equal(direct.source, 'direct');
	assert.deepEqual(calls, ['https://a.test', play.base]);
});

test('cancel pending DNS before any HTTP request', async () => {
	const controller = new AbortController();
	const result = resolveInstance(play, controller.signal, assert.fail, () => new Promise(() => {}), assert.fail);
	controller.abort();
	await assert.rejects(result, {name: 'AbortError'});
});

test('bounded JSON document, no cookies, redirects or HTTPS downgrade', async (t) => {
	let data;
	t.mock.method(globalThis, 'fetch', async (url, init) => {
		assert.equal(url, 'https://play.test/.well-known/kitsulan');
		assert.equal(init.credentials, 'omit');
		assert.equal(init.redirect, 'error');
		return Response.json(data);
	});
	for (const [base_url, expected] of [['/', play.base], ['https://chat.test:8443/base/', 'https://chat.test:8443/base'],
		['http://chat.test', null], ['https://a@chat.test', null], ['//chat.test', null], ['https://chat.test/' + 'a'.repeat(8192), null]]) {
		data = {version: 1, base_url};
		assert.equal(await wellKnown(play.base, signal), expected);
	}
	data = {version: 2, base_url: '/'};
	assert.equal(await wellKnown(play.base, signal), null);
});

test('external login follows explicit opt-in on the selected instance only', () => {
	const base = 'https://club.test';
	const club = {id: 'club', name: 'Club'};
	rememberSso(base + '/', [{...club, loginEnabled: true}, {id: 'profile'}, {id: 'off', loginEnabled: false}]);
	assert.deepEqual(ssoProviders(base), [club]);
	assert.deepEqual(ssoProviders('https://other.test'), []);
	rememberSso(base, []);
	assert.deepEqual(ssoProviders(base + '/'), []);
});
