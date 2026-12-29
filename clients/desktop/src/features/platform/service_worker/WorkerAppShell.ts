// SPDX-License-Identifier: AGPL-3.0-or-later

import {APP_SHELL_BUILD_META_NAME, WORKER_CACHE_PREFIX} from '@app/features/platform/service_worker/WorkerCacheCleanup';

export interface PrecacheEntry {
	readonly url: string;
	readonly integrity: string | null;
}

export interface AppShellRuntime {
	readonly caches: CacheStorage;
	readonly fetch: (request: Request) => Promise<Response>;
	readonly origin: string;
	readonly precacheName: string;
}

export function readAppShellBuildId(html: string): string | null {
	for (const [tag] of html.matchAll(/<meta\b[^>]*>/giu)) {
		if (tag.match(/\bname=["']([^"']+)["']/iu)?.[1] === APP_SHELL_BUILD_META_NAME) {
			return tag.match(/\bcontent=["']([^"']+)["']/iu)?.[1] ?? null;
		}
	}
	return null;
}

async function findCachedAsset(runtime: AppShellRuntime, request: Request): Promise<Response | undefined> {
	const names = (await runtime.caches.keys()).filter((name) => name.startsWith(`${WORKER_CACHE_PREFIX}-precache-`));
	for (const cacheName of names) {
		const cached = await runtime.caches.match(request, {cacheName});
		if (cached?.ok && cached.type !== 'opaque' && !cached.redirected) {
			// CacheStorage.match ignores Request.integrity, even when reusing an older build.
			const digest = await crypto.subtle.digest('SHA-384', await cached.clone().arrayBuffer());
			if (request.integrity !== `sha384-${btoa(String.fromCharCode(...new Uint8Array(digest)))}`) continue;
			return cached;
		}
	}
	return undefined;
}

async function precacheEntry(runtime: AppShellRuntime, cache: Cache, entry: PrecacheEntry): Promise<void> {
	const request = new Request(new URL(entry.url, runtime.origin), {
		mode: 'cors',
		credentials: 'omit',
		cache: entry.integrity ? 'default' : 'reload',
		integrity: entry.integrity ?? '',
	});
	const response =
		(entry.integrity ? await findCachedAsset(runtime, request) : undefined) ?? (await runtime.fetch(request));
	const isHtml = response.headers.get('content-type')?.toLowerCase().includes('text/html');
	if (!response.ok || response.redirected || isHtml || response.type === 'opaque') {
		throw new Error(`Precache failed: ${entry.url}`);
	}
	await cache.put(request, response);
}

export async function precacheAssets(runtime: AppShellRuntime, manifest: ReadonlyArray<PrecacheEntry>): Promise<void> {
	const cache = await runtime.caches.open(runtime.precacheName);
	const assets = manifest.filter((entry) => entry.integrity !== null);
	const metadata = manifest.filter((entry) => entry.integrity === null);
	await Promise.all([
		...assets.map((entry) => precacheEntry(runtime, cache, entry)),
		...metadata.map((entry) => precacheEntry(runtime, cache, entry).catch(() => undefined)),
	]);
}

// Only static build assets belong in Cache Storage. A navigation can contain account
// data or point to a newer deployment, so never save or replay the server's HTML.
export async function fetchAppShellNavigation(
	fetchPage: (request: Request) => Promise<Response>,
	request: Request,
	language: string,
): Promise<Response> {
	try {
		return await fetchPage(request);
	} catch (error) {
		if (request.signal.aborted) throw error;
		return offlinePage(language);
	}
}

function offlinePage(language: string): Response {
	const ru = /^ru(?:-|$)/i.test(language);
	const title = ru ? 'Нет связи с сервером' : 'Can’t reach the server';
	const hint = ru
		? 'Проверьте подключение. Когда сеть появится, KitsuLAN повторит попытку автоматически.'
		: 'Check your connection. KitsuLAN will try again when your device comes back online.';
	const retry = ru ? 'Повторить' : 'Try again';
	const nonce = crypto.randomUUID();
	const html = `<!doctype html>
<html lang="${ru ? 'ru' : 'en'}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title} · KitsuLAN</title>
<style nonce="${nonce}">
:root {color-scheme:dark; background:#1a181e; color:#f4f4f6; --accent:#ff955d}
body {margin:0; display:grid; min-height:100dvh; place-items:center; font:1rem/1.5 system-ui,sans-serif}
main {max-width:26rem; padding:2rem}
strong {color:var(--accent)}
h1 {font-size:1.6rem; line-height:1.2; margin:.75rem 0}
p {margin:0 0 1.5rem}
button {border:none; border-radius:.5rem; background:#ad4518; color:white; padding:.7rem 1.3rem; font:inherit; font-weight:600; cursor:pointer}
button:focus-visible {outline:2px solid var(--accent); outline-offset:3px}
@media (prefers-color-scheme:light) {:root {color-scheme:light; background:#f6f5f8; color:#22212a; --accent:#ad4518}}
</style>
</head>
<body>
<main><strong>KitsuLAN</strong><h1>${title}</h1><p>${hint}</p><button type="button">${retry}</button></main>
<script nonce="${nonce}">
const retry = () => location.reload();
document.querySelector('button').addEventListener('click', retry);
window.addEventListener('online', retry, {once:true});
// Losing the route to this instance may leave navigator.onLine true throughout.
// Probe a fixed public path only. Never replay a chat URL in the background.
async function checkServer() {
	// If metadata works from the start, a broken document route must not loop on reload.
	let wasUnavailable = false;
	for (const delay of [0, 3000, 7000, 15000, 30000, 60000]) {
		await new Promise(resolve => setTimeout(resolve, delay));
		if (document.hidden || !navigator.onLine) continue;
		try {
			const response = await fetch('/kitsulan-build.json', {
				method:'HEAD', credentials:'omit', cache:'no-store', redirect:'error',
				signal:AbortSignal.timeout(5000)
			});
			if (response.ok && response.headers.get('content-type')?.includes('application/json')) {
				if (wasUnavailable) retry();
				return;
			}
		} catch {}
		wasUnavailable = true;
	}
}
checkServer();
</script>
</body></html>`;
	return new Response(html, {
		status: 503,
		headers: {
			'Content-Type': 'text/html; charset=utf-8',
			'Cache-Control': 'no-store',
			'Referrer-Policy': 'no-referrer',
			'Content-Security-Policy': `default-src 'none'; connect-src 'self'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'`,
		},
	});
}
