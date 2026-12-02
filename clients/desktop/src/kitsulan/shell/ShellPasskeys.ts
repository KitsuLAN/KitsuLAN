// SPDX-License-Identifier: AGPL-3.0-or-later
// Ключ доступа через системный браузер в оболочке Tauri (Р315, Р331). С Tauri говорит только страница
// оболочки: окно аккаунта присылает адрес страницы ключа и варианты WebAuthn, оболочка зовёт
// `passkey_ceremony` и возвращает окну ответ ключа или код ошибки. Церемония одна на приложение: новая
// отменяет прежнюю — та вернёт `cancelled`.

import type {FrameToShell, ShellToFrame} from '@app/kitsulan/shell/FrameProtocol';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {invoke} from '@tauri-apps/api/core';

type Post = (slotId: string, message: ShellToFrame) => void;

class ShellPasskeys {
	/** Идущая церемония и её окно: открыть снова или отменить может только оно. */
	private current: {readonly slotId: string; readonly id: string} | null = null;

	/** Сообщение окна о ключе доступа; `true` — разобрано здесь. */
	receive(slotId: string, message: FrameToShell, post: Post): boolean {
		switch (message.type) {
			case 'passkey': {
				const {id, page, kind, options} = message;
				const result = (response: unknown, error: string | null) =>
					post(slotId, {type: 'passkey-result', id, response, error});
				if (!nativeShell) {
					result(null, 'unavailable');
					return true;
				}
				this.current = {slotId, id};
				invoke<unknown>('passkey_ceremony', {page, kind, options})
					.then(
						(response) => result(response, null),
						(error: unknown) => result(null, typeof error === 'string' ? error : 'io'),
					)
					.finally(() => {
						if (this.current?.id === id) this.current = null;
					});
				return true;
			}
			case 'passkey-reopen':
				if (this.owns(slotId, message.id)) void invoke('passkey_reopen');
				return true;
			case 'passkey-cancel':
				if (this.owns(slotId, message.id)) void invoke('passkey_cancel');
				return true;
			default:
				return false;
		}
	}

	private owns(slotId: string, id: string): boolean {
		return this.current?.slotId === slotId && this.current.id === id;
	}
}

export default new ShellPasskeys();
