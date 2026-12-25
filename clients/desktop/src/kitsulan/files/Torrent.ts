// SPDX-License-Identifier: AGPL-3.0-or-later
// «Скачать торрентом» (Ш6б): у большого вложения есть `.torrent` на узле Kitsunebi — гибрид v1+v2+v3,
// приватный (Р216, Р217). Отзывной пропуск в рой даёт ядро тому, кто видит канал; `.torrent` несёт
// его в трекере и веб-сиде (ключом узла, Р366), поэтому торрент-клиент качает и с узла, и у других
// участников.

import {type AttachmentLike, largeFile, swarmAddressPass} from '@app/kitsulan/files/SwarmPass';
import {passParam} from '@kitsulan/files/src/KitsunebiUrl';

/** Торрент есть у большого файла Kitsunebi (Р219) с каналом в адресе. */
export const hasTorrent = (attachment: AttachmentLike): boolean => largeFile(attachment) !== null;

/** Скачать `.torrent` вложения: узел отдаёт его файлом (`Content-Disposition: attachment`). */
export async function downloadTorrent(attachment: AttachmentLike, current: () => boolean): Promise<void> {
	const file = largeFile(attachment);
	if (file === null) throw new Error('у вложения нет торрента');
	const url = new URL(`${file.blobUrl}/${file.hex}/torrent`);
	const pass = await swarmAddressPass(file);
	if (!current()) return;
	url.searchParams.set(passParam(pass), pass);
	url.searchParams.set('name', attachment.filename);
	const link = document.createElement('a');
	link.href = url.toString();
	link.rel = 'noopener noreferrer';
	link.click();
}
