// SPDX-License-Identifier: AGPL-3.0-or-later
// Где работает мост WebAuthn (Р315, Р331). Без Fluxer и без интерфейса: его импортируют швы проверок
// доступности ключей, а они — ниже по дереву, чем окна Fluxer.

import {frameBinding} from '@app/kitsulan/shell/FrameLink';

/** Клиент — внутри приложения Tauri (окно оболочки или окно аккаунта в ней). */
export function insideTauri(): boolean {
	try {
		return typeof window !== 'undefined' && '__TAURI_INTERNALS__' in (window.top ?? window);
	} catch {
		return false;
	}
}

/**
 * Окно аккаунта в приложении Tauri: в самом окне ключа нет (страница — `tauri://localhost`, ключ
 * привязан к имени сервера), его спрашивает системный браузер через оболочку.
 */
export function passkeyBridgeActive(): boolean {
	return frameBinding !== null && insideTauri();
}
