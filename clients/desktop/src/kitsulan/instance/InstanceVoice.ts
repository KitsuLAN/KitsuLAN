// SPDX-License-Identifier: AGPL-3.0-or-later
// Голос инстанса (Ш7): настроен ли LiveKit и верхний предел битрейта голосового канала (Р261) — из
// `GetInstanceInfo`, запоминаются при обнаружении инстанса. Предел становится функцией гильдии Fluxer
// (`AUDIO_BITRATE_*`): ползунок битрейта в настройках канала доходит до него, без платных уровней (Д8).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const maxBitrateByInstance = new Map<string, number>();

export function rememberInstanceVoice(instanceUrl: string, maxBitrate: number): void {
	maxBitrateByInstance.set(trimSlashes(instanceUrl), maxBitrate);
}

/** Верхний предел битрейта голосового канала текущего инстанса, бит/с; не знаем — 0. */
export function currentMaxVoiceBitrate(): number {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? (maxBitrateByInstance.get(trimSlashes(api)) ?? 0) : 0;
}
