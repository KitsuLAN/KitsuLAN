// SPDX-License-Identifier: AGPL-3.0-or-later
import {KitsunebiRefused} from '../files/KitsunebiUpload';

export interface SmallFile {
	file: Blob;
	hash: Uint8Array;
}

const encoder = new TextEncoder();
const header = (kind: 'KNH1' | 'KNB1', count: number) =>
	new Uint8Array([...encoder.encode(kind), count >> 8, count & 255]);

function verify(actual: Uint8Array, expected: Uint8Array): void {
	if (actual.length !== expected.length || actual.some((value, i) => value !== expected[i])) {
		throw new Error('Invalid Kitsunebi batch response');
	}
}

export async function presence(
	hashes: Uint8Array<ArrayBuffer>,
	reply: Uint8Array,
	digest: (blob: Blob) => Promise<Uint8Array>,
): Promise<Array<boolean>> {
	const count = hashes.length / 32;
	const prefix = header('KNH1', count);
	verify(reply.subarray(0, 6), prefix);
	if (reply.length !== 38 + Math.ceil(count / 8) || reply[reply.length - 1] & (255 >> (count % 8 || 8))) {
		throw new Error('Invalid KNH1 bitmap');
	}
	verify(reply.subarray(6, 38), await digest(new Blob([prefix, hashes])));
	return Array.from({length: count}, (_, i) => Boolean(reply[38 + (i >> 3)] & (128 >> (i % 8))));
}

export function* batches<T extends SmallFile>(files: Array<T>, limit: number): Generator<Array<T>> {
	let group: Array<T> = [];
	let size = 0;
	for (const item of files) {
		if (item.file.size > limit || item.file.size > 65536 || !item.file.size) throw new RangeError('Invalid batch size');
		if (group.length === 128 || size + item.file.size > limit) {
			yield group;
			group = [];
			size = 0;
		}
		group.push(item);
		size += item.file.size;
	}
	if (group.length) yield group;
}

function encode(files: Array<SmallFile>): Blob {
	const parts: Array<BlobPart> = [header('KNB1', files.length)];
	for (const {file, hash} of files) {
		const entry = new Uint8Array(36);
		entry.set(hash);
		new DataView(entry.buffer).setUint32(32, file.size);
		parts.push(entry, file);
	}
	return new Blob(parts, {type: 'application/octet-stream'});
}

// Потеря ответа не означает, что узел не принял пакет. При ручном повторе
// publishRelease заново запрашивает наличие объектов.
function networkFailure(error: unknown): never {
	if (error instanceof TypeError) throw new KitsunebiRefused(0, null);
	throw error;
}

// false — у узла нет маршрута KNB1. Ошибки прав и целостности не маскируем.
export async function uploadBatch(
	files: Array<SmallFile>,
	grant: (size: number) => Promise<{uploadUrl: string; passport: string}>,
	advance: (size: number) => void,
	signal?: AbortSignal,
): Promise<boolean> {
	let pending = files;
	for (let attempt = 0; ; attempt++) {
		signal?.throwIfAborted();
		const {uploadUrl, passport} = await grant(pending.reduce((sum, item) => sum + item.file.size, 0));
		if (!uploadUrl.endsWith('/blob')) throw new Error('Invalid Kitsunebi URL');
		const response = await fetch(uploadUrl.slice(0, -4) + 'batch/upload', {
			method: 'POST',
			redirect: 'error',
			headers: {Authorization: 'Bearer ' + passport, 'Kitsunebi-Batch-Quota': 'items'},
			body: encode(pending),
			signal,
		}).catch(networkFailure);
		if (!attempt && [404, 405, 501].includes(response.status)) return false;
		if (response.status !== 200) throw new KitsunebiRefused(response.status, response.headers.get('kitsunebi-error'));
		const bytes = new Uint8Array(await response.arrayBuffer().catch(networkFailure));
		if (bytes.length !== 6 + 38 * pending.length) throw new Error('Invalid KNB1 length');
		verify(bytes.subarray(0, 6), header('KNB1', pending.length));
		const view = new DataView(bytes.buffer);
		const retry: Array<SmallFile> = [];
		let accepted = 0;
		for (const [i, item] of pending.entries()) {
			const offset = 6 + 38 * i;
			verify(bytes.subarray(offset, offset + 32), item.hash);
			if (view.getUint32(offset + 34) !== 0) throw new Error('Invalid KNB1 entry');
			const status = view.getUint16(offset + 32);
			if (status === 201) accepted += item.file.size;
			else if (attempt === 0 && (status === 429 || status === 503)) retry.push(item);
			else throw new KitsunebiRefused(status, status === 507 ? 'publisher_quota_exceeded' : null);
		}
		if (accepted) advance(accepted);
		if (!retry.length) return true;
		pending = retry;
	}
}
