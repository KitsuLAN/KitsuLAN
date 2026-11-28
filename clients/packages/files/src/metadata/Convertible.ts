// SPDX-License-Identifier: AGPL-3.0-or-later
// Какие картинки режим «со сжатием» переводит в WebP (Р213): фото — с потерями, PNG — без потерь.
// Анимации (GIF, APNG, анимированный WebP, HEIF-последовательности) и уже WebP не переводятся — их
// только чистят от метаданных.

import {ascii, startsWith} from './Bytes';
import {isIsobmff} from './Isobmff';
import {isJpeg} from './Jpeg';
import {isPng} from './Png';

export type WebpEncoding = 'lossy' | 'lossless';

const HEIF_STILL = new Set(['heic', 'heix', 'heim', 'mif1', 'mif2', 'avif']);
const HEIF_SEQUENCE = new Set(['msf1', 'hevs', 'avis']);

function ftypBrands(bytes: Uint8Array): Set<string> {
	const brands = new Set<string>();
	if (!isIsobmff(bytes)) return brands;
	const size = (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
	const end = Math.min(size, bytes.length);
	const at = (i: number) => String.fromCharCode(bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]);
	if (end >= 16) brands.add(at(8));
	for (let i = 16; i + 4 <= end; i += 4) brands.add(at(i));
	return brands;
}

/** PNG с анимацией: кусок `acTL` до первого `IDAT`. */
function isAnimatedPng(bytes: Uint8Array): boolean {
	const acTL = ascii('acTL');
	const idat = ascii('IDAT');
	for (let i = 8; i + 8 <= bytes.length; ) {
		if (startsWith(bytes, acTL, i + 4)) return true;
		if (startsWith(bytes, idat, i + 4)) return false;
		const length = ((bytes[i] << 24) | (bytes[i + 1] << 16) | (bytes[i + 2] << 8) | bytes[i + 3]) >>> 0;
		i += 12 + length;
	}
	return false;
}

/** Как перевести файл в WebP; не картинка для перевода — null. Нужны байты до первого кадра PNG. */
export function webpEncoding(bytes: Uint8Array): WebpEncoding | null {
	if (isJpeg(bytes)) return 'lossy';
	if (isPng(bytes)) return isAnimatedPng(bytes) ? null : 'lossless';
	const brands = ftypBrands(bytes);
	if ([...brands].some((brand) => HEIF_SEQUENCE.has(brand))) return null;
	return [...brands].some((brand) => HEIF_STILL.has(brand)) ? 'lossy' : null;
}
