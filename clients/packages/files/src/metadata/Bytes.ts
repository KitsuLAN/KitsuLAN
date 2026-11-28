// SPDX-License-Identifier: AGPL-3.0-or-later
// Чтение и сборка байтов для разборщиков форматов.

/** Файл не того вида, что обещает его начало: разборщик оставляет его как есть. */
export class Malformed extends Error {}

export const ascii = (text: string): Uint8Array => Uint8Array.from(text, (char) => char.charCodeAt(0));

export function startsWith(bytes: Uint8Array, prefix: Uint8Array, offset = 0): boolean {
	if (offset + prefix.length > bytes.length) return false;
	for (let i = 0; i < prefix.length; i++) if (bytes[offset + i] !== prefix[i]) return false;
	return true;
}

export function readU16(bytes: Uint8Array, offset: number, little: boolean): number {
	if (offset + 2 > bytes.length) throw new Malformed();
	return little ? bytes[offset] | (bytes[offset + 1] << 8) : (bytes[offset] << 8) | bytes[offset + 1];
}

export function readU32(bytes: Uint8Array, offset: number, little: boolean): number {
	if (offset + 4 > bytes.length) throw new Malformed();
	const b = bytes.subarray(offset, offset + 4);
	const value = little ? b[0] | (b[1] << 8) | (b[2] << 16) | (b[3] << 24) : (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
	return value >>> 0;
}

export function u16(value: number, little: boolean): Uint8Array {
	return little ? Uint8Array.of(value & 0xff, value >>> 8) : Uint8Array.of(value >>> 8, value & 0xff);
}

export function u32(value: number, little: boolean): Uint8Array {
	const bytes = [value >>> 24, (value >>> 16) & 0xff, (value >>> 8) & 0xff, value & 0xff];
	return Uint8Array.from(little ? bytes.reverse() : bytes);
}

export function concat(parts: ReadonlyArray<Uint8Array>): Uint8Array {
	let length = 0;
	for (const part of parts) length += part.length;
	const out = new Uint8Array(length);
	let offset = 0;
	for (const part of parts) {
		out.set(part, offset);
		offset += part.length;
	}
	return out;
}
