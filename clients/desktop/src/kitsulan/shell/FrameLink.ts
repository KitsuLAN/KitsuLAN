// SPDX-License-Identifier: AGPL-3.0-or-later
// Окно оболочки изнутри (Ш5.3д, Р109): привязка к аккаунту и сообщения оболочке. Без Fluxer —
// его швы импортируют этот модуль, а не наоборот.

import {
	envelope,
	type FrameBinding,
	type FrameToShell,
	isShellWindow,
	readFrameBinding,
	type ShellToFrame,
	unwrap,
} from '@app/kitsulan/shell/FrameProtocol';

/** Привязка этого окна, прочитанная при запуске; `null` — Fluxer открыт не в окне оболочки. */
export const frameBinding: FrameBinding | null =
	typeof window === 'undefined' || isShellWindow() ? null : readFrameBinding(window.name);

/** Fluxer в окне оболочки: аккаунтами и значком приложения ведает оболочка. */
export function inShellFrame(): boolean {
	return frameBinding !== null;
}

/** Инстанс, к которому окно без аккаунта ведёт вход; `null` — инстанс адреса страницы. */
export function frameInstanceUrl(): string | null {
	return frameBinding?.instanceUrl ?? null;
}

export function postToShell(message: FrameToShell): void {
	if (frameBinding === null) return;
	window.parent.postMessage(envelope(message), location.origin);
}

/** Сообщения оболочки этому окну; возвращает отписку. */
export function onShellMessage(listener: (message: ShellToFrame) => void): () => void {
	if (frameBinding === null) return () => {};
	const handle = (event: MessageEvent) => {
		if (event.source !== window.parent || event.origin !== location.origin) return;
		const message = unwrap<ShellToFrame>(event.data);
		if (message !== null) listener(message);
	};
	window.addEventListener('message', handle);
	return () => window.removeEventListener('message', handle);
}
