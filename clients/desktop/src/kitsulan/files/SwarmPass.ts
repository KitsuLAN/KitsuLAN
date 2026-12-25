// SPDX-License-Identifier: AGPL-3.0-or-later
// Загрузчик получает билет чтения одного файла, внешний клиент — отзывной пропуск раздачи.
import {bytesOfHex} from '@app/kitsulan/rest/Convert';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {ownKitsunebiFile} from '@app/kitsulan/files/AttachmentUrls';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {swarmExportKey} from '@kitsulan/files/src/NodeKey';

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
export async function swarmPass(file: LargeFile, downloadOnly: boolean): Promise<string> {
	const token = SessionManager.token;
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => token);
	const pass = await api.message.getAttachmentSwarmPass({
		channelId: file.channelId,
		blake3: bytesOfHex(file.hex),
		downloadOnly,
	});
	// Пропуск — того же неймспейса, что и файл: иначе узел откажет.
	if (pass.blobUrl !== file.blobUrl) throw new Error('пропуск в рой — другого неймспейса');
	return pass.passport;
}

/** Пропуск в рой для адреса: только ключ узла. */
export async function swarmAddressPass(file: LargeFile): Promise<string> {
	return swarmExportKey(file.blobUrl, await swarmPass(file, false));
}
