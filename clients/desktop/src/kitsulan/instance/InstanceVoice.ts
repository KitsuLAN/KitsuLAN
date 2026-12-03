// SPDX-License-Identifier: AGPL-3.0-or-later
// Голос инстанса (Ш7): настроен ли LiveKit и верхний предел битрейта голосового канала (Р261) — из
// `GetInstanceInfo`, запоминаются при обнаружении инстанса. Предел становится функцией гильдии Fluxer
// (`AUDIO_BITRATE_*`): ползунок битрейта в настройках канала доходит до него, без платных уровней (Д8).
// Голосовые узлы (Р341) — оттуда же: до них клиент меряет задержку при входе в голос, из них же —
// «Регион голоса» в настройках канала.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import type {VoiceNode} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const maxBitrateByInstance = new Map<string, number>();
const nodesByInstance = new Map<string, ReadonlyArray<VoiceNode>>();

export function rememberInstanceVoice(
	instanceUrl: string,
	maxBitrate: number,
	nodes: ReadonlyArray<VoiceNode> = [],
): void {
	maxBitrateByInstance.set(trimSlashes(instanceUrl), maxBitrate);
	nodesByInstance.set(trimSlashes(instanceUrl), nodes);
}

/** Голосовые узлы текущего инстанса (Р341); не знаем — пусто. */
export function currentVoiceNodes(): ReadonlyArray<VoiceNode> {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? (nodesByInstance.get(trimSlashes(api)) ?? []) : [];
}

/** Верхний предел битрейта голосового канала текущего инстанса, бит/с; не знаем — 0. */
export function currentMaxVoiceBitrate(): number {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? (maxBitrateByInstance.get(trimSlashes(api)) ?? 0) : 0;
}
