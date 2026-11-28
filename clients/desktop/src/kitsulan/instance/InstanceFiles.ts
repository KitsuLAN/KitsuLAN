// SPDX-License-Identifier: AGPL-3.0-or-later
// Узел Kitsunebi инстанса (Ш6а): адрес из `GetInstanceInfo.files_url`, запоминается при обнаружении
// инстанса. Нет адреса — вложений на инстансе нет (`KitsulanCapabilities.attachments`).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {observable, runInAction} from 'mobx';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const filesByInstance = observable.map<string, string>();

export function rememberInstanceFiles(instanceUrl: string, filesUrl: string): void {
	const instance = trimSlashes(instanceUrl);
	runInAction(() => {
		if (filesUrl.trim() === '') filesByInstance.delete(instance);
		else filesByInstance.set(instance, trimSlashes(filesUrl));
	});
}

/** Узел Kitsunebi инстанса по его адресу; null — вложений нет или инстанс ещё не обнаружен. */
export function instanceFilesUrl(instanceUrl: string): string | null {
	return filesByInstance.get(trimSlashes(instanceUrl)) ?? null;
}

/** Узел Kitsunebi инстанса текущей учётной записи. */
export function currentFilesUrl(): string | null {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? instanceFilesUrl(api) : null;
}
