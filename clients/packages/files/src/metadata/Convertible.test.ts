// SPDX-License-Identifier: AGPL-3.0-or-later

import {expect, test} from 'vitest';
import {ascii, concat, u32} from './Bytes';
import {webpEncoding} from './Convertible';

const png = (...chunks: Array<string>) =>
	concat([Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a), ...chunks.map((type) => concat([u32(1, false), ascii(type), ascii('x'), u32(0, false)]))]);
const ftyp = (...brands: Array<string>) => concat([u32(8 + brands.length * 4 + 4, false), ascii('ftyp'), ascii(brands[0]), u32(0, false), ...brands.slice(1).map(ascii)]);

test('photos become lossy WebP, PNG lossless; animations and the rest stay', () => {
	expect(webpEncoding(Uint8Array.of(0xff, 0xd8, 0xff, 0xe1))).toBe('lossy');
	expect(webpEncoding(png('IHDR', 'IDAT', 'IEND'))).toBe('lossless');
	expect(webpEncoding(png('IHDR', 'acTL', 'IDAT'))).toBeNull();
	expect(webpEncoding(ftyp('heic', 'mif1', 'heic'))).toBe('lossy');
	expect(webpEncoding(ftyp('avif', 'mif1', 'avif'))).toBe('lossy');
	expect(webpEncoding(ftyp('avis', 'msf1', 'avif'))).toBeNull();
	expect(webpEncoding(ftyp('isom', 'isom', 'mp41'))).toBeNull();
	expect(webpEncoding(ascii('GIF89a......'))).toBeNull();
	expect(webpEncoding(ascii('RIFF\0\0\0\0WEBPVP8 '))).toBeNull();
});
