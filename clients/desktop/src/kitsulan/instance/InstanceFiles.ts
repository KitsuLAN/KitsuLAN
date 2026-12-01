// SPDX-License-Identifier: AGPL-3.0-or-later
// Узел Kitsunebi инстанса (Ш6а): адрес из `GetInstanceInfo.files_url`, запоминается при обнаружении
// инстанса. Нет адреса — вложений на инстансе нет (`KitsulanCapabilities.attachments`). Рядом — с
// какого размера вложение большое (Ш6б, Р219): оно грузится по частям, у него есть торрент; и включены
// ли публичные файлы — каналы «Релизы» (Р307).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {observable, runInAction} from 'mobx';

const trimSlashes = (url: string): string => url.trim().replace(/\/+$/u, '');

const filesByInstance = observable.map<string, string>();
const largeByInstance = new Map<string, number>();
const publicByInstance = observable.set<string>();

export function rememberInstanceFiles(
	instanceUrl: string,
	filesUrl: string,
	largeAttachmentBytes: number,
	publicFiles = false,
): void {
	const instance = trimSlashes(instanceUrl);
	largeByInstance.set(instance, largeAttachmentBytes);
	runInAction(() => {
		if (filesUrl.trim() === '') filesByInstance.delete(instance);
		else filesByInstance.set(instance, trimSlashes(filesUrl));
		if (publicFiles) publicByInstance.add(instance);
		else publicByInstance.delete(instance);
	});
}

/** Включены ли на инстансе текущей учётной записи публичные файлы (Р307): можно публиковать релизы. */
export function currentPublicFiles(): boolean {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? publicByInstance.has(trimSlashes(api)) : false;
}

/** С какого размера вложение инстанса большое; не знаем — `Infinity`: всё грузится одним запросом. */
export function largeAttachmentBytes(instanceUrl: string): number {
	return largeByInstance.get(trimSlashes(instanceUrl)) || Number.POSITIVE_INFINITY;
}

/** То же для инстанса текущей учётной записи. */
export function currentLargeAttachmentBytes(): number {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	return api ? largeAttachmentBytes(api) : Number.POSITIVE_INFINITY;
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
