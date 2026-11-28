// SPDX-License-Identifier: AGPL-3.0-or-later
// Большой файл (Ш6б) в режиме «со сжатием» (Р213) не читается целиком: в WebP он не переводится, а у
// видео MP4 и MOV читаются только заголовки верхних боксов и сами боксы метаданных (`moov`, `udta`,
// `meta`, XMP) — они малы. Их чистит тот же код пакета, что и маленькие файлы, а размеры не меняются,
// поэтому чистые боксы встают на место прежних, а кадры (`mdat`) идут из файла как есть.

import {concat} from '@kitsulan/files/src/metadata/Bytes';
import {isHeif, isIsobmff} from '@kitsulan/files/src/metadata/Isobmff';
import {stripMetadata} from '@kitsulan/files/src/metadata/StripMetadata';

const METADATA_BOXES = new Set(['moov', 'udta', 'meta', 'uuid']);
// Бокс метаданных больше — не читаем: у обычного ролика `moov` — мегабайты.
const MAX_BOX = 64 * 1024 * 1024;

interface TopBox {
	readonly type: string;
	readonly start: number;
	readonly end: number;
}

const bytesOf = async (blob: Blob): Promise<Uint8Array> => new Uint8Array(await blob.arrayBuffer());

async function topBoxes(file: Blob): Promise<Array<TopBox> | null> {
	const result: Array<TopBox> = [];
	let offset = 0;
	while (offset + 8 <= file.size) {
		const view = new DataView((await bytesOf(file.slice(offset, offset + 16))).buffer);
		const type = String.fromCharCode(view.getUint8(4), view.getUint8(5), view.getUint8(6), view.getUint8(7));
		let size = view.getUint32(0);
		if (size === 1) size = view.byteLength >= 16 ? Number(view.getBigUint64(8)) : 0;
		else if (size === 0) size = file.size - offset;
		if (size < 8 || offset + size > file.size) return null;
		result.push({type, start: offset, end: offset + size});
		offset += size;
	}
	return result;
}

/** Большое видео без метаданных; не MP4 и не MOV, HEIF или не разобрать — тот же файл. */
export async function stripLargeVideo(file: Blob): Promise<Blob> {
	const head = await bytesOf(file.slice(0, 64));
	if (!isIsobmff(head) || isHeif(head)) return file;
	const boxes = await topBoxes(file);
	if (boxes === null || boxes[0]?.type !== 'ftyp') return file;
	const ftyp = await bytesOf(file.slice(boxes[0].start, boxes[0].end));
	const parts: Array<BlobPart> = [];
	let cursor = 0;
	for (const box of boxes) {
		if (!METADATA_BOXES.has(box.type) || box.end - box.start > MAX_BOX) continue;
		// Пакет чистит файл целиком: ему даётся `ftyp` и один бокс, обратно берётся бокс.
		const alone = concat([ftyp, await bytesOf(file.slice(box.start, box.end))]);
		const cleaned = stripMetadata(alone);
		if (cleaned === alone) continue;
		parts.push(file.slice(cursor, box.start), cleaned.slice(ftyp.length) as Uint8Array<ArrayBuffer>);
		cursor = box.end;
	}
	if (parts.length === 0) return file;
	parts.push(file.slice(cursor));
	return new Blob(parts, {type: file.type});
}
