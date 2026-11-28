// SPDX-License-Identifier: AGPL-3.0-or-later
// ISOBMFF — MP4, MOV, HEIC, AVIF: файл из боксов «размер, тип, данные». Метаданные чистятся без
// перекодирования (Р213): размеры боксов и смещения не меняются, поэтому таблицы видео (`stco`) и
// картинок (`iloc`) остаются верными.
//
// - Видео: боксы `udta` и `meta` в `moov` и дорожках — место съёмки (`©xyz`, ключи Apple), модель,
//   время, программа — и XMP в `uuid` становятся пустыми `free` с нулями внутри: плееры их пропускают,
//   а в байтах не остаётся ни строчки.
// - HEIF (HEIC, AVIF): элементы `Exif` и XMP из `iinf` зануляются там, куда указывает `iloc`. Поворот
//   у HEIF — свойство `irot`, а не EXIF: он остаётся.

import {ascii, Malformed, readU16, readU32, startsWith} from './Bytes';

const FTYP = ascii('ftyp');
const FREE = ascii('free');
const HEIF_BRANDS = new Set(['mif1', 'msf1', 'mif2', 'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'avif', 'avis']);
// Где в видео искать метаданные: `moov` и дорожки.
const MOVIE_CONTAINERS = new Set(['moov', 'trak']);
const MOVIE_METADATA = new Set(['udta', 'meta']);
// XMP в боксе `uuid` (Adobe): be7acfcb-97a9-42e8-9c71-999491e3afac.
const XMP_UUID = Uint8Array.of(0xbe, 0x7a, 0xcf, 0xcb, 0x97, 0xa9, 0x42, 0xe8, 0x9c, 0x71, 0x99, 0x94, 0x91, 0xe3, 0xaf, 0xac);

export const isIsobmff = (bytes: Uint8Array): boolean => startsWith(bytes, FTYP, 4);

interface Box {
	readonly type: string;
	readonly start: number;
	/** Начало данных: после размера, типа, большого размера и `uuid`. */
	readonly body: number;
	readonly end: number;
}

const fourcc = (bytes: Uint8Array, offset: number): string =>
	String.fromCharCode(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]);

function readU64(bytes: Uint8Array, offset: number): number {
	const high = readU32(bytes, offset, false);
	const low = readU32(bytes, offset + 4, false);
	const value = high * 2 ** 32 + low;
	if (!Number.isSafeInteger(value)) throw new Malformed();
	return value;
}

/** Боксы между `from` и `to`. */
function boxes(bytes: Uint8Array, from: number, to: number): Array<Box> {
	const result: Array<Box> = [];
	let i = from;
	while (i + 8 <= to) {
		let size = readU32(bytes, i, false);
		const type = fourcc(bytes, i + 4);
		let body = i + 8;
		if (size === 1) {
			size = readU64(bytes, i + 8);
			body = i + 16;
		} else if (size === 0) {
			size = to - i;
		}
		if (type === 'uuid') body += 16;
		const end = i + size;
		if (size < 8 || end > to || body > end) throw new Malformed();
		result.push({type, start: i, body, end});
		i = end;
	}
	return result;
}

/** Бокс — в пустой `free`: тип меняется, данные — нули. */
function blank(out: Uint8Array, box: Box): void {
	out.set(FREE, box.start + 4);
	out.fill(0, box.start + 8, box.end);
}

function brands(bytes: Uint8Array, ftyp: Box): Set<string> {
	const result = new Set<string>();
	if (ftyp.end - ftyp.body < 8) return result;
	result.add(fourcc(bytes, ftyp.body));
	for (let i = ftyp.body + 8; i + 4 <= ftyp.end; i += 4) result.add(fourcc(bytes, i));
	return result;
}

/** Метаданные видео в `moov` и дорожках; `true` — что-то стёрто. */
function blankMovieMetadata(bytes: Uint8Array, out: Uint8Array, container: Box): boolean {
	let changed = false;
	for (const box of boxes(bytes, container.body, container.end)) {
		if (MOVIE_METADATA.has(box.type)) {
			blank(out, box);
			changed = true;
		} else if (MOVIE_CONTAINERS.has(box.type)) {
			changed = blankMovieMetadata(bytes, out, box) || changed;
		}
	}
	return changed;
}

const isXmp = (bytes: Uint8Array, box: Box): boolean =>
	box.type === 'uuid' && startsWith(bytes, XMP_UUID, box.start + 8);

// --- HEIF ---

/** Номера элементов `Exif` и XMP (`mime` с `application/rdf+xml`) из `iinf`. */
function metadataItems(bytes: Uint8Array, iinf: Box): Set<number> {
	const version = bytes[iinf.body];
	const entries = version === 0 ? iinf.body + 6 : iinf.body + 8;
	const items = new Set<number>();
	for (const infe of boxes(bytes, entries, iinf.end)) {
		if (infe.type !== 'infe') continue;
		const infeVersion = bytes[infe.body];
		if (infeVersion < 2) continue;
		let i = infe.body + 4;
		const id = infeVersion === 2 ? readU16(bytes, i, false) : readU32(bytes, i, false);
		i += infeVersion === 2 ? 2 : 4;
		i += 2; // item_protection_index
		const type = fourcc(bytes, i);
		i += 4;
		if (type === 'Exif') {
			items.add(id);
		} else if (type === 'mime') {
			// item_name и content_type — строки с нулём в конце.
			const nameEnd = bytes.indexOf(0, i);
			if (nameEnd < 0 || nameEnd >= infe.end) continue;
			const typeEnd = bytes.indexOf(0, nameEnd + 1);
			const contentType = String.fromCharCode(...bytes.subarray(nameEnd + 1, typeEnd < 0 ? infe.end : typeEnd));
			if (contentType.startsWith('application/rdf+xml')) items.add(id);
		}
	}
	return items;
}

function readSized(bytes: Uint8Array, offset: number, size: number): number {
	switch (size) {
		case 0:
			return 0;
		case 4:
			return readU32(bytes, offset, false);
		case 8:
			return readU64(bytes, offset);
		default:
			throw new Malformed();
	}
}

interface Extent {
	readonly offset: number;
	readonly length: number;
}

/** Где в файле лежат элементы `items`: по `iloc`, способы 0 (файл) и 1 (`idat`). */
function itemExtents(bytes: Uint8Array, iloc: Box, idat: Box | undefined, items: Set<number>): Array<Extent> {
	const version = bytes[iloc.body];
	let i = iloc.body + 4;
	const offsetSize = bytes[i] >> 4;
	const lengthSize = bytes[i] & 0xf;
	const baseOffsetSize = bytes[i + 1] >> 4;
	const indexSize = version === 0 ? 0 : bytes[i + 1] & 0xf;
	i += 2;
	const count = version < 2 ? readU16(bytes, i, false) : readU32(bytes, i, false);
	i += version < 2 ? 2 : 4;
	const extents: Array<Extent> = [];
	for (let n = 0; n < count; n++) {
		const id = version < 2 ? readU16(bytes, i, false) : readU32(bytes, i, false);
		i += version < 2 ? 2 : 4;
		const method = version === 0 ? 0 : readU16(bytes, i, false) & 0xf;
		if (version !== 0) i += 2;
		i += 2; // data_reference_index
		const base = readSized(bytes, i, baseOffsetSize);
		i += baseOffsetSize;
		const extentCount = readU16(bytes, i, false);
		i += 2;
		for (let e = 0; e < extentCount; e++) {
			i += indexSize;
			const offset = readSized(bytes, i, offsetSize);
			i += offsetSize;
			const length = readSized(bytes, i, lengthSize);
			i += lengthSize;
			if (!items.has(id) || length === 0) continue;
			if (method === 0) extents.push({offset: base + offset, length});
			else if (method === 1 && idat !== undefined) extents.push({offset: idat.body + base + offset, length});
		}
		if (i > iloc.end) throw new Malformed();
	}
	return extents;
}

function blankHeifItems(bytes: Uint8Array, out: Uint8Array, meta: Box): boolean {
	// `meta` — FullBox: версия и флаги перед детьми.
	const children = boxes(bytes, meta.body + 4, meta.end);
	const iinf = children.find((box) => box.type === 'iinf');
	const iloc = children.find((box) => box.type === 'iloc');
	if (iinf === undefined || iloc === undefined) return false;
	const items = metadataItems(bytes, iinf);
	if (items.size === 0) return false;
	const idat = children.find((box) => box.type === 'idat');
	let changed = false;
	for (const extent of itemExtents(bytes, iloc, idat, items)) {
		if (extent.offset + extent.length > bytes.length) throw new Malformed();
		out.fill(0, extent.offset, extent.offset + extent.length);
		changed = true;
	}
	return changed;
}

/** HEIF (HEIC, AVIF) по брендам `ftyp`: у него верхний `meta` — сама картинка. Нужны байты `ftyp`. */
export function isHeif(bytes: Uint8Array): boolean {
	try {
		const ftyp = boxes(bytes, 0, Math.min(bytes.length, 8 + readU32(bytes, 0, false)))[0];
		return ftyp?.type === 'ftyp' && [...brands(bytes, ftyp)].some((brand) => HEIF_BRANDS.has(brand));
	} catch {
		return false;
	}
}

export function stripIsobmff(bytes: Uint8Array): Uint8Array {
	const top = boxes(bytes, 0, bytes.length);
	const ftyp = top[0];
	if (ftyp?.type !== 'ftyp') throw new Malformed();
	const heif = [...brands(bytes, ftyp)].some((brand) => HEIF_BRANDS.has(brand));
	const out = bytes.slice();
	let changed = false;
	for (const box of top) {
		if (box.type === 'moov') {
			changed = blankMovieMetadata(bytes, out, box) || changed;
		} else if (box.type === 'meta') {
			// У HEIF верхний `meta` — сама картинка; у видео — только метаданные.
			if (heif) changed = blankHeifItems(bytes, out, box) || changed;
			else {
				blank(out, box);
				changed = true;
			}
		} else if (box.type === 'udta' || isXmp(bytes, box)) {
			blank(out, box);
			changed = true;
		}
	}
	return changed ? out : bytes;
}
