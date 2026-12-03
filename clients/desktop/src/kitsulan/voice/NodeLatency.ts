// SPDX-License-Identifier: AGPL-3.0-or-later
// Задержка до голосовых узлов (Р341): клиент меряет её перед входом в голос и шлёт ядру в
// `UpdateVoiceState.node_latencies` — по ней ядро выбирает узел звонка в пустом канале, как Discord и
// Stoat. Стук — запрос `no-cors` по адресу узла: годится любой ответ, тело не читается. Первый запрос
// к узлу платит за DNS и TLS — в счёт идёт второй. Весь замер — не дольше секунды: кто не ответил,
// того нет в списке. Замер помнится 10 минут: повторный вход не ждёт; не ответил ни один узел — не
// помнится.

import type {VoiceNode} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';

export interface NodeLatency {
	readonly nodeId: bigint;
	readonly rttMs: number;
}

const BUDGET_MS = 1_000;
const CACHE_MS = 10 * 60_000;

let cached: {key: string; at: number; latencies: Array<NodeLatency>} | null = null;
let pending: {key: string; promise: Promise<Array<NodeLatency>>} | null = null;

/** Задержки до узлов; узел один или их нет — выбирать не из чего, пусто. */
export function nodeLatencies(nodes: ReadonlyArray<VoiceNode>): Promise<Array<NodeLatency>> {
	if (nodes.length < 2) return Promise.resolve([]);
	const key = nodes.map((node) => `${node.nodeId}|${node.probeUrl}`).join(',');
	if (cached !== null && cached.key === key && Date.now() - cached.at < CACHE_MS) {
		return Promise.resolve(cached.latencies);
	}
	if (pending !== null && pending.key === key) return pending.promise;
	const promise = measure(nodes).then((latencies) => {
		if (latencies.length > 0) cached = {key, at: Date.now(), latencies};
		pending = null;
		return latencies;
	});
	pending = {key, promise};
	return promise;
}

async function measure(nodes: ReadonlyArray<VoiceNode>): Promise<Array<NodeLatency>> {
	const controller = new AbortController();
	const timer = setTimeout(() => controller.abort(), BUDGET_MS);
	try {
		const results = await Promise.all(nodes.map((node) => probe(node, controller.signal)));
		return results.filter((result): result is NodeLatency => result !== null);
	} finally {
		clearTimeout(timer);
	}
}

async function probe(node: VoiceNode, signal: AbortSignal): Promise<NodeLatency | null> {
	try {
		await knock(node.probeUrl, signal);
		const started = performance.now();
		await knock(node.probeUrl, signal);
		return {nodeId: node.nodeId, rttMs: Math.max(1, Math.round(performance.now() - started))};
	} catch {
		return null;
	}
}

// `no-cors` — только с переходами по умолчанию: иначе браузер отвергает запрос сразу.
function knock(url: string, signal: AbortSignal): Promise<Response> {
	return fetch(url, {mode: 'no-cors', cache: 'no-store', credentials: 'omit', signal});
}
