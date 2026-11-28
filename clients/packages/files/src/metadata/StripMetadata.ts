// SPDX-License-Identifier: AGPL-3.0-or-later
// Личные метаданные картинки перед отправкой (Р200): место съёмки, камера, время, программа, автор,
// миниатюры. Снимает клиент — до сервера и хранилища они не доходят. Формат узнаётся по началу файла,
// а не по имени или типу.

import {Malformed} from './Bytes';
import {isJpeg, stripJpeg} from './Jpeg';
import {isPng, stripPng} from './Png';
import {isWebp, stripWebp} from './Webp';

/** Сколько первых байтов нужно `hasMetadataFormat`. */
export const FORMAT_HEAD_BYTES = 12;

/** JPEG, PNG или WebP — по первым байтам: остальные файлы целиком читать незачем. */
export const hasMetadataFormat = (head: Uint8Array): boolean => isJpeg(head) || isPng(head) || isWebp(head);

/**
 * Картинка без метаданных. Ничего снимать не нужно, формат не JPEG, PNG или WebP либо файл не
 * разобрать — возвращаются те же байты (тот же объект): отправлять как есть.
 */
export function stripImageMetadata(bytes: Uint8Array): Uint8Array {
	try {
		if (isJpeg(bytes)) return stripJpeg(bytes);
		if (isPng(bytes)) return stripPng(bytes);
		if (isWebp(bytes)) return stripWebp(bytes);
		return bytes;
	} catch (error) {
		if (error instanceof Malformed) return bytes;
		throw error;
	}
}
