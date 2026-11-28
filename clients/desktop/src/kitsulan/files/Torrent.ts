// SPDX-License-Identifier: AGPL-3.0-or-later
// «Скачать торрентом» (Ш6б): у большого вложения есть `.torrent` на узле Kitsunebi — гибрид v1+v2+v3,
// приватный (Р216, Р217). Пропуск в рой на 30 дней даёт ядро тому, кто видит канал; `.torrent` несёт
// его в трекере и веб-сиде, поэтому торрент-клиент качает и с узла, и у других участников.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {ownKitsunebiFile} from '@app/kitsulan/files/AttachmentUrls';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';

interface AttachmentLike {
	readonly url: string | null;
	readonly size: number;
	readonly filename: string;
}

/** Файл Kitsunebi, у которого есть торрент: большой (Р219) и с каналом в адресе. */
function torrentFile(attachment: AttachmentLike) {
	if (attachment.url === null || attachment.size <= currentLargeAttachmentBytes()) return null;
	const file = ownKitsunebiFile(attachment.url);
	return file?.channelId == null ? null : {...file, channelId: file.channelId};
}

export const hasTorrent = (attachment: AttachmentLike): boolean => torrentFile(attachment) !== null;

/** Скачать `.torrent` вложения: узел отдаёт его файлом (`Content-Disposition: attachment`). */
export async function downloadTorrent(attachment: AttachmentLike): Promise<void> {
	const file = torrentFile(attachment);
	if (file === null) throw new Error('у вложения нет торрента');
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	const pass = await api.message.getAttachmentSwarmPass({channelId: file.channelId});
	// Пропуск — того же неймспейса, что и файл: иначе узел откажет.
	if (pass.blobUrl !== file.blobUrl) throw new Error('пропуск в рой — другого неймспейса');
	const url = new URL(`${pass.blobUrl}/${file.hex}/torrent`);
	url.searchParams.set('passport', pass.passport);
	url.searchParams.set('name', attachment.filename);
	const link = document.createElement('a');
	link.href = url.toString();
	link.rel = 'noopener noreferrer';
	link.click();
}
