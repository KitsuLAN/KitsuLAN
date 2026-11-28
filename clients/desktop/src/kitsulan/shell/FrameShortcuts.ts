// SPDX-License-Identifier: AGPL-3.0-or-later
// Сочетания вне фокуса в окне аккаунта (Ш7в, Р272): в оболочке Tauri окно получает их от оболочки по
// `kitsulan.shell.v1` — привязки уходят ей, обратно приходят только переходы «действие нажато /
// отпущено» и статус хука (Р271). Узкий объект формы `GlobalShortcutsApi` Fluxer, а не подделка
// `window.electron`: та включила бы пути Electron по всему клиенту.

import {frameBinding, onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {GlobalShortcutsApi, GlobalShortcutsStatus} from '@app/types/electron.d';
import type {
	GlobalShortcutCaptureEvent,
	GlobalShortcutEvent,
	GlobalShortcutsSyncPayload,
} from '@fluxer/desktop_ipc/src/DesktopBridgeTypes';

/** Пока оболочка не прислала статус: хук не работает, но и ошибки нет. */
const UNKNOWN_STATUS: GlobalShortcutsStatus = {
	backend: 'none',
	platform: navigator.userAgent.includes('Windows') ? 'windows' : 'macos',
	linux: null,
	hooksActive: false,
	hookError: null,
	supportsMouseButtons: true,
	supportsModifierOnly: true,
};

function createFrameShortcutsApi(): GlobalShortcutsApi {
	let status = UNKNOWN_STATUS;
	const statusListeners = new Set<(status: GlobalShortcutsStatus) => void>();
	const eventListeners = new Set<(event: GlobalShortcutEvent) => void>();

	onShellMessage((message) => {
		if (message.type === 'shortcuts-status') {
			status = message.status;
			for (const listener of statusListeners) listener(status);
		} else if (message.type === 'shortcut') {
			for (const listener of eventListeners) listener(message.event);
		}
	});

	const listen = <T>(set: Set<T>, listener: T) => {
		set.add(listener);
		return () => {
			set.delete(listener);
		};
	};
	const recheck = async () => {
		postToShell({type: 'shortcuts-recheck'});
		return status;
	};

	return {
		async sync(payload: GlobalShortcutsSyncPayload) {
			postToShell({type: 'shortcuts-sync', payload});
		},
		async setPaused(paused: boolean) {
			postToShell({type: 'shortcuts-paused', paused});
		},
		async getStatus() {
			return status;
		},
		onStatus: (listener) => listen(statusListeners, listener),
		onEvent: (listener) => listen(eventListeners, listener),
		setUp: recheck,
		recheck,
		// Портала и прямого ввода (Linux) у оболочки нет.
		async configure() {},
		async setDirectInputEnabled() {
			return status;
		},
		// Запись сочетания из хука — позже: в фокусе клавиша записывается и так (DOM).
		async startCapture() {
			return null;
		},
		async stopCapture() {},
		onCapture: (_listener: (event: GlobalShortcutCaptureEvent) => void) => () => {},
	};
}

/** Мост сочетаний окна в оболочке Tauri; вне её — `null`, и Fluxer остаётся с PTT в фокусе. */
export const frameShortcutsApi: GlobalShortcutsApi | null =
	frameBinding?.nativeShortcuts === true ? createFrameShortcutsApi() : null;
