// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import test from 'node:test';
import {fetchAppShellNavigation, precacheAssets} from '../src/features/platform/service_worker/WorkerAppShell.ts';
import {getWorkerFetchRoute} from '../src/features/platform/service_worker/WorkerFetchRouting.ts';

const origin = 'https://instance.test';
const request = new Request(origin + '/channels/@me?private=personal-value');

test('offline screen handles only client document navigations', () => {
	const route = (path, mode = 'navigate', method = 'GET') =>
		getWorkerFetchRoute({url: new URL(path, origin).href, mode, method}, origin, new Set());
	for (const path of ['/', '/app', '/index.html', '/channels/@me', '/login']) {
		assert.equal(route(path), 'navigation');
	}
	for (const path of ['/admin/login', '/rpc/test', '/files/test', '/oauth2/authorize', 'https://other.test/']) {
		assert.equal(route(path), 'ignore');
	}
	assert.equal(route('/', 'cors'), 'ignore');
	assert.equal(route('/', 'navigate', 'POST'), 'ignore');
});

test('server responses take precedence, including maintenance, redirects and denied access', async () => {
	for (const status of [200, 302, 401, 403, 404, 503]) {
		const response = new Response('server', {status});
		assert.equal(await fetchAppShellNavigation(async () => response, request, 'en'), response);
	}
});

test('network failure shows a self-contained recovery screen without the requested URL', async () => {
	const offline = () => Promise.reject(new TypeError('personal-value'));
	for (const [locale, text] of [['ru-RU', 'Повторить'], ['en-US', 'Try again']]) {
		const page = await fetchAppShellNavigation(offline, request, locale);
		assert.equal(page.status, 503);
		assert.equal(page.headers.get('cache-control'), 'no-store');
		const html = await page.text();
		assert.ok(html.includes(text));
		assert.doesNotMatch(html, /personal-value|https?:|channels\/@me/);
		const nonce = html.match(/<script nonce="([^"]+)"/)[1];
		assert.ok(page.headers.get('content-security-policy').includes("script-src 'nonce-" + nonce + "'"));
	}
});

test('new build verifies cached assets and never stores HTML from metadata endpoints', async () => {
	const saved = [];
	const cache = {put: async (req, res) => saved.push([req.url, await res.text()])};
	const runtime = {
		origin, precacheName: 'fluxer-precache-new',
		caches: {
			keys: async () => ['fluxer-precache-old'],
			match: async () => new Response('old'),
			open: async () => cache,
		},
		fetch: async (req) => {
			assert.equal(req.credentials, 'omit');
			return req.url.endsWith('json')
				? new Response('private', {headers: {'Content-Type': 'text/html; charset=utf-8'}})
				: new Response('new');
		},
	};
	const integrity = 'sha384-' + createHash('sha384').update('new').digest('base64');
	await precacheAssets(runtime, [{url: '/assets/main.js', integrity}, {url: '/version.json', integrity: null}]);
	assert.deepEqual(saved, [[origin + '/assets/main.js', 'new']]);
});

test('recovery retries only after an outage, with a bounded anonymous probe', async () => {
	const page = await fetchAppShellNavigation(async () => { throw new Error(); }, request, 'en');
	const script = (await page.text()).match(/<script nonce="[^"]+">([\s\S]*?)<\/script>/)[1];
	const {runInNewContext} = await import('node:vm');
	for (const [failures, expectedRequests, expectedReloads] of [[0, 1, 0], [1, 2, 1], [10, 6, 0]]) {
		let probes = 0;
		let reloads = 0;
		const events = {};
		await runInNewContext(script, {
			document: {querySelector: () => ({addEventListener() {}})},
			window: {addEventListener: (name, fn) => { events[name] = fn; }},
			location: {reload: () => { reloads++; }},
			navigator: {onLine: true},
			setTimeout: (callback) => callback(),
			AbortSignal,
			fetch: async (url, options) => {
				assert.equal(url, '/kitsulan-build.json');
				assert.equal(options.method, 'HEAD');
				assert.equal(options.credentials, 'omit');
				assert.equal(options.redirect, 'error');
				if (++probes <= failures) throw new Error('offline');
				return Response.json({});
			},
		});
		assert.equal(probes, expectedRequests);
		assert.equal(reloads, expectedReloads);
		events.online();
		assert.equal(reloads, expectedReloads + 1);
	}
});
