// SPDX-License-Identifier: AGPL-3.0-or-later
// EXIF внутри — TIFF: заголовок с порядком байтов и каталоги тегов (IFD). Из всего EXIF нужен только
// поворот: без него телефонная фотография ляжет боком.

import {concat, Malformed, readU16, readU32, u16, u32} from './Bytes';

const ORIENTATION_TAG = 0x0112;
const SHORT = 3;
const IFD_ENTRY = 12;

/** Поворот из каталога IFD0 (1–8); нет его или TIFF не разобрать — null. */
export function orientationOf(tiff: Uint8Array): number | null {
	try {
		const little = tiff[0] === 0x49 && tiff[1] === 0x49;
		if (!little && !(tiff[0] === 0x4d && tiff[1] === 0x4d)) return null;
		if (readU16(tiff, 2, little) !== 42) return null;
		const ifd = readU32(tiff, 4, little);
		const count = readU16(tiff, ifd, little);
		for (let i = 0; i < count; i++) {
			const entry = ifd + 2 + i * IFD_ENTRY;
			if (readU16(tiff, entry, little) !== ORIENTATION_TAG) continue;
			if (readU16(tiff, entry + 2, little) !== SHORT || readU32(tiff, entry + 4, little) !== 1) return null;
			const value = readU16(tiff, entry + 8, little);
			return value >= 1 && value <= 8 ? value : null;
		}
		return null;
	} catch (error) {
		if (error instanceof Malformed) return null;
		throw error;
	}
}

/** TIFF с одним тегом — поворотом (26 байтов): всё, что остаётся от EXIF. */
export function orientationTiff(orientation: number): Uint8Array {
	// «MM» — старший байт первым.
	const little = false;
	return concat([
		Uint8Array.of(0x4d, 0x4d),
		u16(42, little),
		u32(8, little),
		u16(1, little),
		u16(ORIENTATION_TAG, little),
		u16(SHORT, little),
		u32(1, little),
		u16(orientation, little),
		u16(0, little),
		u32(0, little),
	]);
}

/** Поворот, ради которого стоит оставить EXIF: 1 — «как есть», его можно не хранить. */
export function keptOrientation(tiff: Uint8Array): number | null {
	const orientation = orientationOf(tiff);
	return orientation !== null && orientation !== 1 ? orientation : null;
}
