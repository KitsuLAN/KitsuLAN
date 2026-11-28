// SPDX-License-Identifier: AGPL-3.0-or-later
// PNG: подпись и куски «длина, тип, данные, CRC». Уходят текстовые куски (tEXt, zTXt, iTXt: автор,
// программа, комментарии), время (tIME) и EXIF (eXIf) — от него остаётся только поворот. Цвет (iCCP,
// sRGB, gAMA, cHRM), прозрачность, анимация и прочее — как есть; после IEND ничего не остаётся.

import {ascii, concat, Malformed, readU32, startsWith, u32} from './Bytes';
import {keptOrientation, orientationTiff} from './Tiff';

const SIGNATURE = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);
const DROPPED = new Set(['tEXt', 'zTXt', 'iTXt', 'tIME', 'eXIf']);

export const isPng = (bytes: Uint8Array): boolean => startsWith(bytes, SIGNATURE);

const CRC_TABLE = (() => {
	const table = new Uint32Array(256);
	for (let n = 0; n < 256; n++) {
		let c = n;
		for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
		table[n] = c >>> 0;
	}
	return table;
})();

export function crc32(bytes: Uint8Array): number {
	let crc = 0xffffffff;
	for (const byte of bytes) crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8);
	return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type: string, data: Uint8Array): Uint8Array {
	const body = concat([ascii(type), data]);
	return concat([u32(data.length, false), body, u32(crc32(body), false)]);
}

const typeOf = (bytes: Uint8Array, offset: number): string =>
	String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);

export function stripPng(bytes: Uint8Array): Uint8Array {
	const parts: Array<Uint8Array> = [SIGNATURE];
	let changed = false;
	let i = SIGNATURE.length;
	for (;;) {
		if (i + 12 > bytes.length) throw new Malformed();
		const length = readU32(bytes, i, false);
		const type = typeOf(bytes, i + 4);
		const end = i + 12 + length;
		if (end > bytes.length) throw new Malformed();
		if (DROPPED.has(type)) {
			changed = true;
			const orientation = type === 'eXIf' ? keptOrientation(bytes.subarray(i + 8, end - 4)) : null;
			if (orientation !== null) parts.push(chunk('eXIf', orientationTiff(orientation)));
		} else {
			parts.push(bytes.subarray(i, end));
		}
		i = end;
		if (type === 'IEND') {
			if (i < bytes.length) changed = true;
			break;
		}
	}
	return changed ? concat(parts) : bytes;
}
