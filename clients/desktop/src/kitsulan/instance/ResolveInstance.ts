// SPDX-License-Identifier: AGPL-3.0-or-later
// Обнаружение применяется только к имени, введённому человеком. Сохранённые адреса
// и запросы с токеном не проходят через этот модуль.

export interface SrvTarget {
	host: string;
	port: number;
	priority: number;
	weight: number;
}

export type InstanceAddress = {base: string; domain: string | null};
export type DiscoverySource = 'direct' | 'srv' | 'well-known';
export class ServiceDisabled extends Error {}
export class InvalidInstance extends Error {}

export function parseAddress(input: string): InstanceAddress | null {
	const raw = input.trim();
	if (!raw || /[\s\\?#@\x00-\x1f]/.test(raw)) return null;
	const explicit = /^[a-z][a-z0-9+.-]*:\/\//i.test(raw);
	try {
		const rest = explicit ? raw.slice(raw.indexOf('://') + 3) : raw;
		const authority = rest.split('/')[0];
		if (!authority || authority.endsWith(':') || authority.includes('%')) return null;
		const url = new URL(explicit ? raw : `https://${raw}`);
		if (!['https:', 'http:'].includes(url.protocol) || url.port === '0' || url.username || url.password) return null;
		const base = url.origin + url.pathname.replace(/\/+$/, '');
		const hostname = url.hostname.replace(/\.$/, '');
		const bare = !explicit && !/[:/]/.test(raw.replace(/\/$/, '')) && hostname !== 'localhost' &&
			!/^\d+\.\d+\.\d+\.\d+$/.test(hostname) && dnsName(hostname);
		return {base, domain: bare ? hostname : null};
	} catch {
		return null;
	}
}

function dnsName(host: string): boolean {
	return host.length <= 253 && host.split('.').every((part) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(part));
}

// RFC 2782. Выбор без возвращения внутри каждого приоритета.
export function orderedTargets(records: SrvTarget[], random = Math.random): string[] {
	if (records.length === 1 && records[0].host === '.') throw new ServiceDisabled();
	const groups = new Map<number, SrvTarget[]>();
	for (const record of records) {
		const host = record.host.replace(/\.$/, '').toLowerCase();
		if (!dnsName(host) || !record.port) continue;
		if (![record.priority, record.port, record.weight].every((n) => Number.isInteger(n) && n >= 0 && n <= 65535)) continue;
		const target = parseAddress(`https://${host}:${record.port}`);
		if (!target || new URL(target.base).hostname !== host || /^\d+(\.\d+){3}$/.test(host)) continue;
		const group = groups.get(record.priority) ?? [];
		group.push({...record, host: target.base});
		groups.set(record.priority, group);
	}
	const urls = new Set<string>();
	for (const priority of [...groups.keys()].sort((a, b) => a - b)) {
		const pool = groups.get(priority)!;
		while (pool.length && urls.size < 6) {
			const total = pool.reduce((sum, item) => sum + item.weight, 0);
			let draw = random() * (total || pool.length);
			const index = pool.findIndex((item) => (draw -= total ? item.weight : 1) < 0);
			urls.add(pool.splice(index, 1)[0].host);
		}
	}
	return [...urls];
}

export async function wellKnown(base: string, signal: AbortSignal): Promise<string | null> {
	const response = await fetch(base + '/.well-known/kitsulan', {
		signal, credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer', headers: {Accept: 'application/json'},
	});
	if (!response.ok || !response.body || !/^application\/json\s*(?:;|$)/i.test(response.headers.get('content-type') ?? '')) return null;
	const reader = response.body.getReader();
	const decoder = new TextDecoder();
	let text = '';
	let size = 0;
	try {
		while (true) {
			const {done, value} = await reader.read();
			if (done) break;
			size += value.byteLength;
			if (size > 8192) return null;
			text += decoder.decode(value, {stream: true});
		}
	} finally {
		void reader.cancel().catch(() => {});
	}
	const data = JSON.parse(text + decoder.decode());
	if (data?.version !== 1 || typeof data.base_url !== 'string') return null;
	if (data.base_url === '/') return base;
	if (!/^https:\/\/[^/]/i.test(data.base_url)) return null;
	return parseAddress(data.base_url)?.base ?? null;
}

type Lookup = (domain: string) => Promise<SrvTarget[]>;
type Probe<T> = (address: string, signal: AbortSignal) => Promise<T>;

// Ожидание IPC также ограничено, даже если у DNS нет поддержки отмены.
async function bounded<T>(parent: AbortSignal, ms: number, run: (signal: AbortSignal) => Promise<T>): Promise<T> {
	parent.throwIfAborted();
	const controller = new AbortController();
	const cancel = () => controller.abort();
	const timer = setTimeout(cancel, ms);
	parent.addEventListener('abort', cancel, {once: true});
	try {
		const aborted = new Promise<never>((_, reject) => {
			controller.signal.addEventListener('abort', () => reject(controller.signal.reason), {once: true});
		});
		return await Promise.race([aborted, run(controller.signal)]);
	} finally {
		clearTimeout(timer);
		parent.removeEventListener('abort', cancel);
	}
}

export async function resolveInstance<T>(
	input: InstanceAddress,
	signal: AbortSignal,
	probe: Probe<T>,
	lookup?: Lookup,
	readDocument = wellKnown,
): Promise<{address: string; source: DiscoverySource; info: T}> {
	const {base, domain} = input;
	const tried = new Set<string>();
	let failure: unknown;
	async function tryAddress(address: string, source: DiscoverySource, timeout: number) {
		if (tried.has(address)) return;
		tried.add(address);
		try {
			const info = await bounded(signal, timeout, (child) => probe(address, child));
			return {address, source, info};
		} catch (error) {
			signal.throwIfAborted();
			failure = error;
			return;
		}
	}
	if (domain) {
		if (lookup) {
			const records = await bounded(signal, 2500, () => lookup(domain)).catch(() => []);
			for (const address of orderedTargets(records)) {
				const result = await tryAddress(address, 'srv', 3200);
				if (result) return result;
			}
		}
		const delegated = await bounded(signal, 2500, (child) => readDocument(base, child)).catch(() => null);
		if (delegated && delegated !== base) {
			const result = await tryAddress(delegated, 'well-known', 4500);
			if (result) return result;
		}
	}
	const direct = await tryAddress(base, 'direct', 10_000);
	if (direct) return direct;
	throw failure;
}
