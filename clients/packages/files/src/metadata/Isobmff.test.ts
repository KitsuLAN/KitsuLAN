// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, test} from 'vitest';
import {ascii, concat, u16, u32} from './Bytes';
import {stripMetadata} from './StripMetadata';

const box = (type: string, ...parts: Array<Uint8Array | string>): Uint8Array => {
	const body = concat(parts.map((part) => (typeof part === 'string' ? ascii(part) : part)));
	return concat([u32(body.length + 8, false), ascii(type), body]);
};
const fullBox = (type: string, version: number, ...parts: Array<Uint8Array | string>) =>
	box(type, Uint8Array.of(version, 0, 0, 0), ...parts);
const contains = (bytes: Uint8Array, text: string): boolean => Buffer.from(bytes).includes(Buffer.from(text, 'latin1'));
const typesAt = (bytes: Uint8Array): Array<string> => {
	const types: Array<string> = [];
	for (let i = 0; i + 8 <= bytes.length; ) {
		const size = (bytes[i] << 24) | (bytes[i + 1] << 16) | (bytes[i + 2] << 8) | bytes[i + 3];
		types.push(String.fromCharCode(...bytes.subarray(i + 4, i + 8)));
		i += size;
	}
	return types;
};

describe('video', () => {
	const ftyp = box('ftyp', 'isom', u32(512, false), 'isomiso2mp41');
	const mvhd = fullBox('mvhd', 0, new Uint8Array(96));
	const location = box('©xyz', u16(18, false), u16(0, false), '+55.7558+037.6173/');
	const appleKeys = box('meta', box('hdlr', 'mdta'), box('keys', 'com.apple.quicktime.location.ISO6709'), box('ilst', '+55.7558+037.6173'));
	const track = box('trak', fullBox('tkhd', 0, new Uint8Array(80)), box('udta', box('©mak', 'SecretCam')), box('mdia', 'media'));
	const xmp = box('uuid', Uint8Array.of(0xbe, 0x7a, 0xcf, 0xcb, 0x97, 0xa9, 0x42, 0xe8, 0x9c, 0x71, 0x99, 0x94, 0x91, 0xe3, 0xaf, 0xac), '<x:xmpmeta>GPS</x:xmpmeta>');
	const mdat = box('mdat', 'frames-of-video');

	test('metadata boxes become empty free boxes of the same size', () => {
		const input = concat([ftyp, box('moov', mvhd, track, box('udta', location), appleKeys), xmp, mdat]);
		const output = stripMetadata(input);

		expect(output).not.toBe(input);
		expect(output.length).toBe(input.length);
		for (const secret of ['+55.7558', 'SecretCam', 'com.apple', 'GPS']) expect(contains(output, secret)).toBe(false);
		// Видео не тронуто: заголовки и данные на тех же местах.
		expect(Buffer.from(output).indexOf(Buffer.from(mdat))).toBe(input.length - mdat.length);
		expect(Buffer.from(output).includes(Buffer.from(mvhd))).toBe(true);
		expect(typesAt(output)).toEqual(['ftyp', 'moov', 'free', 'mdat']);
	});

	test('a clean video is returned as is', () => {
		const clean = concat([ftyp, box('moov', mvhd), mdat]);
		expect(stripMetadata(clean)).toBe(clean);
	});
});

describe('HEIF', () => {
	const ftyp = box('ftyp', 'heic', u32(0, false), 'mif1heic');
	const exif = concat([u32(6, false), ascii('Exif\0\0MM\0*SecretCam GPS 55.75')]);
	const pixels = ascii('hevc-coded-picture');
	const infe = (id: number, type: string, extra = '') => fullBox('infe', 2, u16(id, false), u16(0, false), type, '\0', extra);

	/** HEIC: картинка в `mdat`, EXIF — в `mdat` (способ 0) или в `idat` (способ 1, `iloc` версии 1). */
	function heic(exifInIdat: boolean): Uint8Array {
		const iinf = fullBox('iinf', 0, u16(3, false), infe(1, 'hvc1'), infe(2, 'Exif'), infe(3, 'mime', 'application/rdf+xml\0'));
		const xmp = ascii('<x:xmpmeta>GPS</x:xmpmeta>');
		const build = (mdatStart: number) => {
			const pictureAt = mdatStart + 8;
			const exifAt = pictureAt + pixels.length;
			const xmpAt = exifAt + (exifInIdat ? 0 : exif.length);
			const entry = (id: number, method: number, offset: number, length: number) =>
				concat([u16(id, false), ...(exifInIdat ? [u16(method, false)] : []), u16(0, false), u16(1, false), u32(offset, false), u32(length, false)]);
			const iloc = exifInIdat
				? fullBox('iloc', 1, Uint8Array.of(0x44, 0x00), u16(3, false), entry(1, 0, pictureAt, pixels.length), entry(2, 1, 0, exif.length), entry(3, 0, xmpAt, xmp.length))
				: fullBox('iloc', 0, Uint8Array.of(0x44, 0x00), u16(3, false), entry(1, 0, pictureAt, pixels.length), entry(2, 0, exifAt, exif.length), entry(3, 0, xmpAt, xmp.length));
			const idat = exifInIdat ? [box('idat', exif)] : [];
			const meta = fullBox('meta', 0, box('hdlr', 'pict'), iinf, iloc, box('iprp', box('ipco', box('irot', '\x01'))), ...idat);
			const mdat = box('mdat', pixels, ...(exifInIdat ? [] : [exif]), xmp);
			return {meta, mdat};
		};
		// Смещения в `iloc` зависят от длины `meta`; она от смещений не зависит.
		const {meta} = build(0);
		const {meta: placed, mdat} = build(ftyp.length + meta.length);
		return concat([ftyp, placed, mdat]);
	}

	for (const inIdat of [false, true]) {
		test(`EXIF and XMP items are zeroed where iloc points${inIdat ? ' (idat)' : ''}; the picture and rotation stay`, () => {
			const input = heic(inIdat);
			const output = stripMetadata(input);

			expect(output.length).toBe(input.length);
			for (const secret of ['SecretCam', 'GPS']) expect(contains(output, secret)).toBe(false);
			expect(contains(output, 'hevc-coded-picture')).toBe(true);
			expect(contains(output, 'irot')).toBe(true);
			expect(typesAt(output)).toEqual(['ftyp', 'meta', 'mdat']);
		});
	}

	test('a broken box tree is returned as is', () => {
		const broken = concat([box('ftyp', 'isom'), u32(9999, false), ascii('moov')]);
		expect(stripMetadata(broken)).toBe(broken);
	});
});

test('HEIF is told from video by the ftyp brands', async () => {
	const {isHeif} = await import('./Isobmff');
	const ftyp = (...brands: Array<string>) =>
		concat([u32(8 + 4 + 4 * brands.length, false), ascii('ftyp'), ascii(brands[0]), u32(0, false), ...brands.slice(1).map(ascii)]);
	expect(isHeif(ftyp('heic', 'mif1', 'heic'))).toBe(true);
	expect(isHeif(ftyp('isom', 'isom', 'mp41'))).toBe(false);
	expect(isHeif(ascii('not a box at all'))).toBe(false);
});
