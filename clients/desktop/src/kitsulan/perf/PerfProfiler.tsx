// SPDX-License-Identifier: AGPL-3.0-or-later
// Замеры клиента (Р333): `<Profiler>` React вокруг корня приложения и сборщик метрик — только в
// профилирующей сборке (`KITSULAN_PROFILE=1`, `react-dom/profiling`). В обычной сборке корень не меняется:
// условие известно при сборке, ветка с `Profiler` выбрасывается, сценарии (`PerfHarness`) не грузятся.

import {recordCommit} from '@app/kitsulan/perf/PerfCommits';
import {Profiler, type ProfilerOnRenderCallback, type ReactNode} from 'react';

const onRender: ProfilerOnRenderCallback = (_id, _phase, actualDuration) => recordCommit(actualDuration);

let installed = false;

export function withPerfProfiler(node: ReactNode): ReactNode {
	if (!import.meta.env.KITSULAN_PROFILE) return node;
	if (!installed) {
		installed = true;
		void import('@app/kitsulan/perf/PerfHarness').then(({installPerfHarness}) => installPerfHarness());
	}
	return (
		<Profiler id="app" onRender={onRender}>
			{node}
		</Profiler>
	);
}
