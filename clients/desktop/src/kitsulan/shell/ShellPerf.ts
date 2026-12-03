// SPDX-License-Identifier: AGPL-3.0-or-later
// Замеры клиента (Р333): итог сценариев окна аккаунта (профилирующая сборка) оболочка Tauri отдаёт
// команде `perf_report` — та пишет его в файл `KITSULAN_PERF_OUT`. С Tauri говорит только оболочка.

import type {FrameToShell} from '@app/kitsulan/shell/FrameProtocol';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {invoke} from '@tauri-apps/api/core';

/** Сообщение окна об итоге замеров; `true` — разобрано здесь. */
export function receivePerf(message: FrameToShell): boolean {
	if (message.type !== 'perf-report') return false;
	if (nativeShell) void invoke('perf_report', {json: message.json}).catch(() => {});
	return true;
}
