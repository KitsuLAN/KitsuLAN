// SPDX-License-Identifier: AGPL-3.0-or-later
// Короткие ссылки на чужие сайты (Р340): `GetInstanceInfo.external_short_links` — включил ли их
// администратор; запоминается при обнаружении инстанса. Ссылки на свои адреса есть всегда.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {observable, runInAction} from 'mobx';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const withExternal = observable.set<string>();

export function rememberExternalShortLinks(instanceUrl: string, external: boolean): void {
	const instance = trimSlashes(instanceUrl);
	runInAction(() => {
		if (external) withExternal.add(instance);
		else withExternal.delete(instance);
	});
}

/** Можно ли на инстансе текущей учётной записи сокращать ссылки на чужие сайты. */
export function currentExternalShortLinks(): boolean {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api !== undefined && withExternal.has(trimSlashes(api));
}
