// SPDX-License-Identifier: AGPL-3.0-or-later
// Загрузка файла в Kitsunebi. Небольшой — одним `PUT` (Ш6а). Большой (Ш6б) — по частям, «tus 2.0»
// (Р220): черновик IETF «Resumable Uploads for HTTP», draft-16, версия совместимости 11; на узле —
// модуль `Kitsunebi.Resumable`.
//
// Браузер не видит ответов 1xx, поэтому загрузка создаётся пустой (§ 17.2) и дописывается одним
// `PATCH` с ходом отправки. Оборвалась связь — `HEAD` даёт смещение, `PATCH` продолжает с него; узел
// назвал другое смещение (`409`) — с него. Отменили — загрузка удаляется.

const INTEROP = '11';
const RETRIES = 6;

/** Узел отказал: `status` — код ответа (0 — нет связи), `code` — `Kitsunebi-Error`. */
export class KitsunebiRefused extends Error {
	constructor(
		readonly status: number,
		readonly code: string | null,
	) {
		super(`Kitsunebi: ${status} ${code ?? ''}`);
	}
}

class OffsetMismatch extends Error {
	constructor(readonly offset: number) {
		super(`Kitsunebi: смещение ${offset}`);
	}
}

const refusal = (response: Response) => new KitsunebiRefused(response.status, response.headers.get('kitsunebi-error'));

/** `PUT` файла целиком; `fetch` хода отправки не сообщает, поэтому XHR. */
export function uploadWhole(
	url: string,
	passport: string,
	body: Blob,
	onProgress: (loaded: number) => void,
	signal?: AbortSignal,
): Promise<{blake3: string}> {
	return send('PUT', url, body, {Authorization: `Bearer ${passport}`}, onProgress, signal);
}

/** Есть ли файл `hex` в неймспейсе загрузки (Р214): тогда грузить его не нужно. */
export async function fileExists(uploadUrl: string, hex: string, passport: string, signal?: AbortSignal) {
	const response = await fetch(`${uploadUrl}/${hex}`, {
		method: 'HEAD',
		headers: {Authorization: `Bearer ${passport}`},
		signal,
	});
	return response.status === 204;
}

/** Загрузить файл по частям; ответ узла — `{blake3}`. `onProgress` — сколько байтов уже у узла. */
export async function uploadInParts(
	uploadUrl: string,
	passport: string,
	file: Blob,
	onProgress: (loaded: number) => void,
	signal?: AbortSignal,
): Promise<{blake3: string}> {
	const created = await fetch(uploadUrl, {
		method: 'PUT',
		headers: {
			Authorization: `Bearer ${passport}`,
			'Upload-Complete': '?0',
			'Upload-Length': String(file.size),
			'Upload-Draft-Interop-Version': INTEROP,
		},
		signal,
	});
	const location = created.headers.get('location');
	if (created.status !== 201 || location === null) throw refusal(created);
	let offset = 0;
	for (let attempt = 0; ; attempt++) {
		try {
			return await append(location, offset, file, onProgress, signal);
		} catch (error) {
			if (signal?.aborted) {
				void fetch(location, {method: 'DELETE'}).catch(() => undefined);
				throw error;
			}
			if (error instanceof OffsetMismatch) {
				offset = error.offset;
				continue;
			}
			const retryable = error instanceof KitsunebiRefused && (error.status === 0 || error.status >= 500);
			if (!retryable || attempt >= RETRIES) throw error;
			await pause(1000 * 2 ** attempt, signal);
			offset = await currentOffset(location, signal);
		}
	}
}

async function currentOffset(location: string, signal?: AbortSignal): Promise<number> {
	const response = await fetch(location, {
		method: 'HEAD',
		headers: {'Upload-Draft-Interop-Version': INTEROP},
		cache: 'no-store',
		signal,
	}).catch(() => null);
	if (response === null) throw new KitsunebiRefused(0, null);
	const offset = Number(response.headers.get('upload-offset'));
	if (response.status !== 204 || !Number.isSafeInteger(offset)) throw refusal(response);
	return offset;
}

function pause(ms: number, signal?: AbortSignal): Promise<void> {
	return new Promise((resolve, reject) => {
		const timer = setTimeout(resolve, ms);
		signal?.addEventListener(
			'abort',
			() => {
				clearTimeout(timer);
				reject(signal.reason);
			},
			{once: true},
		);
	});
}

/** `PATCH` остатка файла с `offset`. */
function append(
	location: string,
	offset: number,
	file: Blob,
	onProgress: (loaded: number) => void,
	signal?: AbortSignal,
): Promise<{blake3: string}> {
	const headers = {
		'Content-Type': 'application/partial-upload',
		'Upload-Offset': String(offset),
		'Upload-Complete': '?1',
		'Upload-Draft-Interop-Version': INTEROP,
	};
	return send('PATCH', location, file.slice(offset), headers, (loaded) => onProgress(offset + loaded), signal);
}

/** Отправка с ходом (XHR); ответ узла `201` с `{blake3}`. */
function send(
	method: 'PUT' | 'PATCH',
	url: string,
	body: Blob,
	headers: Record<string, string>,
	onProgress: (loaded: number) => void,
	signal?: AbortSignal,
): Promise<{blake3: string}> {
	return new Promise((resolve, reject) => {
		if (signal?.aborted) {
			reject(signal.reason);
			return;
		}
		const xhr = new XMLHttpRequest();
		const abort = () => xhr.abort();
		const settle = () => signal?.removeEventListener('abort', abort);
		xhr.open(method, url);
		for (const [name, value] of Object.entries(headers)) xhr.setRequestHeader(name, value);
		xhr.responseType = 'json';
		xhr.upload.onprogress = (event) => onProgress(event.loaded);
		xhr.onload = () => {
			settle();
			const response = xhr.response as {blake3?: unknown} | null;
			if (xhr.status === 201 && typeof response?.blake3 === 'string') {
				resolve({blake3: response.blake3});
			} else if (xhr.status === 409 && xhr.getResponseHeader('upload-offset') !== null) {
				reject(new OffsetMismatch(Number(xhr.getResponseHeader('upload-offset'))));
			} else {
				reject(new KitsunebiRefused(xhr.status, xhr.getResponseHeader('kitsunebi-error')));
			}
		};
		xhr.onerror = () => {
			settle();
			reject(new KitsunebiRefused(0, null));
		};
		xhr.onabort = () => {
			settle();
			reject(signal?.reason ?? new DOMException('Загрузка отменена', 'AbortError'));
		};
		signal?.addEventListener('abort', abort, {once: true});
		xhr.send(body);
	});
}
