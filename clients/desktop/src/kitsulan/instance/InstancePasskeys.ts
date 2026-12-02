// SPDX-License-Identifier: AGPL-3.0-or-later
// Ключи доступа инстанса (Ш5.5, Р29, Р315): `GetInstanceInfo.instance.passkeys` — у инстанса есть имя в DNS
// (по голому IP ключей нет); запоминается при обнаружении инстанса. В окне Tauri WebAuthn нет — мост
// через системный браузер позже (Р315), там ключи спрятаны.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {observable, runInAction} from 'mobx';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const withPasskeys = observable.set<string>();

export function rememberInstancePasskeys(instanceUrl: string, passkeys: boolean): void {
	const instance = trimSlashes(instanceUrl);
	runInAction(() => {
		if (passkeys) withPasskeys.add(instance);
		else withPasskeys.delete(instance);
	});
}

/** Клиент — внутри приложения Tauri (окно или фрейм аккаунта). */
function insideTauri(): boolean {
	try {
		return typeof window !== 'undefined' && '__TAURI_INTERNALS__' in (window.top ?? window);
	} catch {
		return false;
	}
}

/** Можно ли здесь ключи доступа: инстанс текущей учётной записи их знает, и это не окно Tauri. */
export function currentPasskeys(): boolean {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api !== undefined && withPasskeys.has(trimSlashes(api)) && !insideTauri();
}
