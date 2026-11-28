// SPDX-License-Identifier: AGPL-3.0-or-later
// JPEG: сегменты с маркерами `FF xx`. Метаданные — в APPn и COM; данные картинки (таблицы, кадр,
// сканы) не трогаются.
//
// Оставляются: APP0 (JFIF), APP2 с профилем ICC (цвета), APP14 Adobe (как декодировать CMYK) и поворот
// из EXIF — новым маленьким APP1. Уходят: остальной EXIF (место съёмки, камера, время, миниатюра), XMP,
// IPTC и Photoshop (APP13), прочие APPn, комментарии и всё после конца картинки — так телефоны
// приклеивают вторые снимки и карты глубины со своим EXIF.

import {ascii, concat, Malformed, readU16, startsWith, u16} from './Bytes';
import {keptOrientation, orientationTiff} from './Tiff';

const MARKER = 0xff;
const SOS = 0xda;
const EOI = 0xd9;
const APP0 = 0xe0;
const APP1 = 0xe1;
const APP2 = 0xe2;
const APP14 = 0xee;
const APP15 = 0xef;
const COM = 0xfe;

const EXIF = ascii('Exif\0\0');
const ICC = ascii('ICC_PROFILE\0');
const ADOBE = ascii('Adobe');

export const isJpeg = (bytes: Uint8Array): boolean => bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;

// Маркеры без длины: RSTn и TEM.
const standalone = (marker: number): boolean => (marker >= 0xd0 && marker <= 0xd7) || marker === 0x01;

/** Нужен ли сегмент картинке; `payload` — данные сегмента после длины. */
function kept(marker: number, payload: Uint8Array): boolean {
	if (marker === APP0) return true;
	if (marker === APP2) return startsWith(payload, ICC);
	if (marker === APP14) return startsWith(payload, ADOBE);
	if (marker >= APP1 && marker <= APP15) return false;
	return marker !== COM;
}

/** APP1 с одним поворотом. */
function orientationSegment(orientation: number): Uint8Array {
	const exif = concat([EXIF, orientationTiff(orientation)]);
	return concat([Uint8Array.of(MARKER, APP1), u16(exif.length + 2, false), exif]);
}

/** Конец энтропийных данных скана: первый маркер, кроме `FF 00` (экранирование) и RSTn. */
function scanEnd(bytes: Uint8Array, from: number): number {
	for (let i = from; i + 1 < bytes.length; i++) {
		if (bytes[i] !== MARKER) continue;
		const next = bytes[i + 1];
		if (next === 0x00 || (next >= 0xd0 && next <= 0xd7)) {
			i++;
			continue;
		}
		return i;
	}
	throw new Malformed();
}

export function stripJpeg(bytes: Uint8Array): Uint8Array {
	const parts: Array<Uint8Array> = [bytes.subarray(0, 2)];
	let changed = false;
	let orientationWritten = false;
	let i = 2;
	for (;;) {
		if (i + 1 >= bytes.length || bytes[i] !== MARKER) throw new Malformed();
		// Перед маркером бывают заполняющие `FF`.
		let marker = bytes[i + 1];
		while (marker === MARKER) {
			i++;
			if (i + 1 >= bytes.length) throw new Malformed();
			marker = bytes[i + 1];
		}
		if (marker === EOI) {
			parts.push(Uint8Array.of(MARKER, EOI));
			if (i + 2 < bytes.length) changed = true;
			break;
		}
		if (standalone(marker)) {
			parts.push(bytes.subarray(i, i + 2));
			i += 2;
			continue;
		}
		const length = readU16(bytes, i + 2, false);
		const end = i + 2 + length;
		if (length < 2 || end > bytes.length) throw new Malformed();
		const payload = bytes.subarray(i + 4, end);
		if (marker === SOS) {
			const dataEnd = scanEnd(bytes, end);
			parts.push(bytes.subarray(i, dataEnd));
			i = dataEnd;
			continue;
		}
		if (kept(marker, payload)) {
			parts.push(bytes.subarray(i, end));
		} else {
			changed = true;
			const orientation =
				marker === APP1 && startsWith(payload, EXIF) ? keptOrientation(payload.subarray(EXIF.length)) : null;
			if (orientation !== null && !orientationWritten) {
				parts.push(orientationSegment(orientation));
				orientationWritten = true;
			}
		}
		i = end;
	}
	return changed ? concat(parts) : bytes;
}
