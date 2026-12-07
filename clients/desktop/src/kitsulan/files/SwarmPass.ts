// SPDX-License-Identifier: AGPL-3.0-or-later
// Пропуск в рой (Ш6б): большой файл Kitsunebi (Р219) с каналом в адресе качают торрентом или
// загрузчиком клиента (Р304). Пропуск на 30 дней даёт ядро тому, кто видит канал; он открывает и
// скачивание с узла. Загрузчик шлёт паспорт заголовком; в адрес (`.torrent`) идёт ключ узла (Р366).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {ownKitsunebiFile} from '@app/kitsulan/files/AttachmentUrls';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {addressPass} from '@kitsulan/files/src/NodeKey';

export interface AttachmentLike {
	readonly url: string | null;
	readonly size: number;
	readonly filename: string;
}

export interface LargeFile {
	/** Адрес неймспейса на узле: `{узел}/v1/ns/{неймспейс}/blob`. */
	readonly blobUrl: string;
	readonly hex: string;
	readonly channelId: bigint;
}

/** Большое вложение на узле Kitsunebi инстанса, с каналом в адресе; иначе null. */
export function largeFile(attachment: AttachmentLike): LargeFile | null {
	if (attachment.url === null || attachment.size <= currentLargeAttachmentBytes()) return null;
	const file = ownKitsunebiFile(attachment.url);
	return file?.channelId == null ? null : {blobUrl: file.blobUrl, hex: file.hex, channelId: file.channelId};
}

/** Пропуск в рой для файла канала. */
export async function swarmPass(file: Pick<LargeFile, 'blobUrl' | 'channelId'>): Promise<string> {
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	const pass = await api.message.getAttachmentSwarmPass({channelId: file.channelId});
	// Пропуск — того же неймспейса, что и файл: иначе узел откажет.
	if (pass.blobUrl !== file.blobUrl) throw new Error('пропуск в рой — другого неймспейса');
	return pass.passport;
}

/** Пропуск в рой для адреса: ключ узла, а узел ключа не дал — паспорт. */
export async function swarmAddressPass(file: Pick<LargeFile, 'blobUrl' | 'channelId'>): Promise<string> {
	return addressPass(file.blobUrl, await swarmPass(file));
}
