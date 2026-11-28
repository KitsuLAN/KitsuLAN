// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, test} from 'vitest';
import {ascii, concat, readU32, u16, u32} from './Bytes';
import {crc32} from './Png';
import {FORMAT_HEAD_BYTES, hasMetadataFormat, stripImageMetadata} from './StripMetadata';
import {orientationOf, orientationTiff} from './Tiff';

const contains = (bytes: Uint8Array, part: Uint8Array | string): boolean =>
	Buffer.from(bytes).includes(typeof part === 'string' ? Buffer.from(part, 'latin1') : Buffer.from(part));

/** TIFF с моделью камеры (строка за каталогом) и, если задан, поворотом. */
function tiff(little: boolean, orientation: number | null): Uint8Array {
	const make = ascii('SecretCam\0');
	const count = orientation === null ? 1 : 2;
	const entries = [concat([u16(0x010f, little), u16(2, little), u32(make.length, little), u32(8 + 2 + count * 12 + 4, little)])];
	if (orientation !== null) {
		entries.push(concat([u16(0x0112, little), u16(3, little), u32(1, little), u16(orientation, little), u16(0, little)]));
	}
	return concat([ascii(little ? 'II' : 'MM'), u16(42, little), u32(8, little), u16(count, little), ...entries, u32(0, little), make]);
}

describe('TIFF', () => {
	test('reads the orientation in both byte orders', () => {
		expect(orientationOf(tiff(true, 6))).toBe(6);
		expect(orientationOf(tiff(false, 3))).toBe(3);
		expect(orientationOf(tiff(false, null))).toBeNull();
		expect(orientationOf(orientationTiff(8))).toBe(8);
		expect(orientationOf(Uint8Array.of(0x4d, 0x4d, 0, 42, 0, 0, 0, 99))).toBeNull();
	});
});

describe('JPEG', () => {
	const segment = (marker: number, payload: Uint8Array | string): Uint8Array => {
		const data = typeof payload === 'string' ? ascii(payload) : payload;
		return concat([Uint8Array.of(0xff, marker), u16(data.length + 2, false), data]);
	};
	const jfif = segment(0xe0, 'JFIF\0\x01\x02');
	const icc = segment(0xe2, 'ICC_PROFILE\0\x01\x01colors');
	const adobe = segment(0xee, 'Adobe\0\x64');
	// Таблица, кадр, два скана (как у прогрессивного JPEG) — в данных скана экранированный FF и RST0.
	const frame = concat([
		segment(0xdb, 'quant-table'),
		segment(0xc2, 'frame-header'),
		segment(0xc4, 'huffman-1'),
		segment(0xda, 'scan-1'),
		Uint8Array.of(0x12, 0xff, 0x00, 0x34, 0xff, 0xd0, 0x56),
		segment(0xc4, 'huffman-2'),
		segment(0xda, 'scan-2'),
		Uint8Array.of(0x78, 0xff, 0x00, 0x9a),
	]);
	const jpeg = (...parts: Array<Uint8Array>) => concat([Uint8Array.of(0xff, 0xd8), ...parts, Uint8Array.of(0xff, 0xd9)]);

	test('keeps the picture, colour and orientation, drops the rest', () => {
		const exif = segment(0xe1, concat([ascii('Exif\0\0'), tiff(true, 6)]));
		const xmp = segment(0xe1, 'http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>GPS 55.75 37.61</x:xmpmeta>');
		const iptc = segment(0xed, 'Photoshop 3.0\0author');
		const comment = segment(0xfe, 'secret comment');
		// Второй снимок, который телефоны приклеивают за концом первого, — со своим EXIF.
		const appended = jpeg(exif);
		const input = concat([jpeg(jfif, exif, xmp, icc, iptc, adobe, comment, frame), appended]);

		const output = stripImageMetadata(input);

		expect(output).not.toBe(input);
		for (const gone of ['SecretCam', 'GPS', 'Photoshop', 'secret comment']) expect(contains(output, gone)).toBe(false);
		const orientation = segment(0xe1, concat([ascii('Exif\0\0'), orientationTiff(6)]));
		expect(output).toEqual(jpeg(jfif, orientation, icc, adobe, frame));
	});

	test('orientation 1 leaves no EXIF at all', () => {
		const input = jpeg(segment(0xe1, concat([ascii('Exif\0\0'), tiff(false, 1)])), frame);
		expect(stripImageMetadata(input)).toEqual(jpeg(frame));
	});

	test('a clean or truncated file is returned as is', () => {
		const clean = jpeg(jfif, icc, frame);
		expect(stripImageMetadata(clean)).toBe(clean);
		const truncated = jpeg(segment(0xfe, 'secret')).subarray(0, 8);
		expect(stripImageMetadata(truncated)).toBe(truncated);
	});
});

describe('PNG', () => {
	const signature = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);
	const chunk = (type: string, data: Uint8Array | string): Uint8Array => {
		const body = concat([ascii(type), typeof data === 'string' ? ascii(data) : data]);
		return concat([u32(body.length - 4, false), body, u32(crc32(body), false)]);
	};
	const header = chunk('IHDR', Uint8Array.of(0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0));
	const colour = chunk('sRGB', Uint8Array.of(0));
	const pixels = chunk('IDAT', 'compressed-pixels');
	const end = chunk('IEND', '');

	test('drops text, time and EXIF except the orientation', () => {
		const input = concat([
			signature,
			header,
			colour,
			chunk('tEXt', 'Author\0Secret Person'),
			chunk('iTXt', 'XML:com.adobe.xmp\0\0\0\0\0GPS'),
			chunk('zTXt', 'Comment\0\0zz'),
			chunk('tIME', Uint8Array.of(7, 234, 11, 28, 12, 0, 0)),
			chunk('eXIf', tiff(false, 8)),
			pixels,
			end,
			ascii('trailing secret'),
		]);

		const output = stripImageMetadata(input);

		expect(output).toEqual(concat([signature, header, colour, chunk('eXIf', orientationTiff(8)), pixels, end]));
		expect(contains(output, 'Secret')).toBe(false);
	});

	test('a clean file is returned as is', () => {
		const clean = concat([signature, header, pixels, end]);
		expect(stripImageMetadata(clean)).toBe(clean);
	});
});

describe('WebP', () => {
	const chunk = (type: string, data: Uint8Array | string): Uint8Array => {
		const bytes = typeof data === 'string' ? ascii(data) : data;
		return concat([ascii(type), u32(bytes.length, true), bytes, ...(bytes.length % 2 ? [Uint8Array.of(0)] : [])]);
	};
	const riff = (...chunks: Array<Uint8Array>) => {
		const body = concat([ascii('WEBP'), ...chunks]);
		return concat([ascii('RIFF'), u32(body.length, true), body]);
	};
	// ICC 0x20, альфа 0x10, EXIF 0x08, XMP 0x04; холст 1×1.
	const vp8x = (flags: number) => chunk('VP8X', Uint8Array.of(flags, 0, 0, 0, 0, 0, 0, 0, 0, 0));
	const icc = chunk('ICCP', 'icc-profile');
	const image = chunk('VP8L', 'lossless-pixels');

	test('drops XMP and EXIF except the orientation, fixes the flags and the size', () => {
		const exif = chunk('EXIF', concat([ascii('Exif\0\0'), tiff(true, 5)]));
		const input = riff(vp8x(0x20 | 0x10 | 0x08 | 0x04), icc, image, exif, chunk('XMP ', '<x:xmpmeta>GPS</x:xmpmeta>'));

		const output = stripImageMetadata(input);

		expect(output).toEqual(riff(vp8x(0x20 | 0x10 | 0x08), icc, image, chunk('EXIF', orientationTiff(5))));
		expect(readU32(output, 4, true)).toBe(output.length - 8);
		expect(contains(output, 'SecretCam')).toBe(false);
	});

	test('orientation 1 clears the EXIF flag', () => {
		const input = riff(vp8x(0x08), image, chunk('EXIF', tiff(false, 1)));
		expect(stripImageMetadata(input)).toEqual(riff(vp8x(0), image));
	});

	test('a simple WebP carries no metadata', () => {
		const simple = riff(image);
		expect(stripImageMetadata(simple)).toBe(simple);
	});
});

test('other formats are returned as is', () => {
	const gif = ascii('GIF89a\x01\x00\x01\x00comment');
	expect(stripImageMetadata(gif)).toBe(gif);
	expect(hasMetadataFormat(gif.subarray(0, FORMAT_HEAD_BYTES))).toBe(false);
	expect(hasMetadataFormat(ascii('RIFF\0\0\0\0WEBP'))).toBe(true);
	expect(hasMetadataFormat(Uint8Array.of(0xff, 0xd8, 0xff, 0xe0))).toBe(true);
});
