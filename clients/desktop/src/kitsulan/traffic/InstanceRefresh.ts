// SPDX-License-Identifier: AGPL-3.0-or-later
// Описание инстанса при экономии трафика (Р367, шаг 5): Fluxer перечитывает его (`GetInstanceInfo`) раз в
// 5 минут и при возврате в окно (`InstanceNoticeState`); в режиме — только после переподключения шлюза
// (новая сессия или `Resumed`) и не чаще раза в 5 минут: частые обрывы мобильной сети его не размножают.
// Отсчёт — с запуска: при запуске описание читает сам Fluxer, первая сессия его не повторяет.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';

const MIN_INTERVAL_MS = 5 * 60_000;

let lastAt = Date.now();

export function refreshInstanceAfterReconnect(): void {
	if (!PassiveMode.on) return;
	const now = Date.now();
	if (now - lastAt < MIN_INTERVAL_MS) return;
	if (RuntimeConfig.getSnapshotOrNull()?.features.self_hosted !== true) return;
	lastAt = now;
	RuntimeConfig.revalidateDiscovery().catch(() => {
		// Описание подождёт следующего переподключения.
	});
}
