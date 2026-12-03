// SPDX-License-Identifier: AGPL-3.0-or-later
// Замеры клиента (Р333): коммиты React из `<Profiler>` (`PerfProfiler`). Пишутся всегда, пока идёт
// профилирующая сборка; сценарий `PerfHarness` берёт свои по времени.

export const commits: Array<{readonly at: number; readonly duration: number}> = [];

export function recordCommit(duration: number): void {
	commits.push({at: performance.now(), duration});
	if (commits.length > 50_000) commits.splice(0, 25_000);
}
