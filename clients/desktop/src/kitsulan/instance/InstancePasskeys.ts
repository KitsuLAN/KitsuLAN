// SPDX-License-Identifier: AGPL-3.0-or-later
// Ключи доступа инстанса (Ш5.5, Р29, Р315): `GetInstanceInfo.instance.passkeys` — у инстанса есть имя в DNS
// (по голому IP ключей нет); запоминается при обнаружении инстанса. В приложении Tauri ключ спрашивает
// системный браузер — мост (Р331); он есть в окнах аккаунтов оболочки.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {insideTauri, passkeyBridgeActive} from '@app/kitsulan/passkey/BridgeAvailability';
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

/**
 * Можно ли здесь ключи доступа: инстанс текущей учётной записи их знает, и это не приложение Tauri
 * без моста (окно вне оболочки).
 */
export function currentPasskeys(): boolean {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api !== undefined && withPasskeys.has(trimSlashes(api)) && (!insideTauri() || passkeyBridgeActive());
}
