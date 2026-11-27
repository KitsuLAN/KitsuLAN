// SPDX-License-Identifier: AGPL-3.0-or-later

import type {
	SessionCredentialMirror,
	StoredSessionMirror,
} from '@app/features/platform/state/auth_session/SessionCredentialMirror';
import {postToShell} from '@app/kitsulan/shell/FrameLink';
import {type FrameBinding, frameName} from '@app/kitsulan/shell/FrameProtocol';

/**
 * Какой аккаунт поднимать — у окна оболочки свой указатель, в памяти и в имени окна, а не общий
 * `fluxer:auth:active-account-key` (Ш5.3д, Р109): окна разных аккаунтов одной вкладки не перетирают
 * друг друга и не трогают обычную вкладку Fluxer. Токен — только в памяти: после перезагрузки окна
 * Fluxer берёт его из записи аккаунта (указатель без учётных данных — `qualified`).
 */
export class FrameCredentialMirror implements SessionCredentialMirror {
	private mirror: StoredSessionMirror;

	constructor(private readonly binding: FrameBinding) {
		this.mirror = {storageKey: binding.accountKey, userId: null, token: null};
	}

	read(): StoredSessionMirror {
		return this.mirror;
	}

	write(mirror: StoredSessionMirror): void {
		this.mirror = mirror;
		window.name = frameName({...this.binding, accountKey: mirror.storageKey});
		if (mirror.storageKey === null) postToShell({type: 'signed-out'});
	}

	async persist(mirror: StoredSessionMirror): Promise<void> {
		this.write(mirror);
	}
}
