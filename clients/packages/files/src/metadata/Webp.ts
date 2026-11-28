// SPDX-License-Identifier: AGPL-3.0-or-later
// WebP: контейнер RIFF из кусков «FourCC, длина, данные». Метаданные бывают только в расширенном виде
// (первый кусок VP8X): EXIF — от него остаётся поворот — и XMP уходят, флаги VP8X и длина RIFF
// пересчитываются. Простой WebP (один кусок VP8 или VP8L) метаданных не несёт.

import {ascii, concat, Malformed, readU32, startsWith, u32} from './Bytes';
import {keptOrientation, orientationTiff} from './Tiff';

const RIFF = ascii('RIFF');
const WEBP = ascii('WEBP');
const EXIF_PREFIX = ascii('Exif\0\0');
// Флаги VP8X (первый байт данных): ICC 0x20, альфа 0x10, EXIF 0x08, XMP 0x04, анимация 0x02.
const EXIF_FLAG = 0x08;
const XMP_FLAG = 0x04;

export const isWebp = (bytes: Uint8Array): boolean => startsWith(bytes, RIFF) && startsWith(bytes, WEBP, 8);

const fourcc = (bytes: Uint8Array, offset: number): string =>
	String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);

function chunk(type: string, data: Uint8Array): Uint8Array {
	const pad = data.length % 2 === 1 ? [Uint8Array.of(0)] : [];
	return concat([ascii(type), u32(data.length, true), data, ...pad]);
}

export function stripWebp(bytes: Uint8Array): Uint8Array {
	const end = Math.min(bytes.length, 8 + readU32(bytes, 4, true));
	if (fourcc(bytes, 12) !== 'VP8X') return bytes;
	if (readU32(bytes, 16, true) < 10) throw new Malformed();
	const parts: Array<Uint8Array> = [];
	let changed = end < bytes.length;
	let exifKept = false;
	let i = 12;
	while (i < end) {
		if (i + 8 > end) throw new Malformed();
		const type = fourcc(bytes, i);
		const size = readU32(bytes, i + 4, true);
		const dataEnd = i + 8 + size;
		if (dataEnd > end) throw new Malformed();
		const next = Math.min(end, dataEnd + (size % 2));
		if (type === 'EXIF') {
			changed = true;
			let tiff = bytes.subarray(i + 8, dataEnd);
			if (startsWith(tiff, EXIF_PREFIX)) tiff = tiff.subarray(EXIF_PREFIX.length);
			const orientation = keptOrientation(tiff);
			if (orientation !== null) {
				parts.push(chunk('EXIF', orientationTiff(orientation)));
				exifKept = true;
			}
		} else if (type === 'XMP ') {
			changed = true;
		} else {
			parts.push(bytes.subarray(i, next));
		}
		i = next;
	}
	if (!changed) return bytes;
	// VP8X — первый кусок, он сохранился: копия с поправленными флагами.
	const header = parts[0].slice();
	header[8] = (header[8] & ~(EXIF_FLAG | XMP_FLAG)) | (exifKept ? EXIF_FLAG : 0);
	parts[0] = header;
	const body = concat([WEBP, ...parts]);
	return concat([RIFF, u32(body.length, true), body]);
}
