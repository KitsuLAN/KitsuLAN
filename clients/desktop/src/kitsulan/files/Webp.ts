// SPDX-License-Identifier: AGPL-3.0-or-later
// Перевод картинки в WebP в отдельном воркере (Р213): по воркеру на картинку, после — закрывается.

import type {WebpRequest, WebpResponse} from '@app/kitsulan/files/WebpWorker';
import type {WebpEncoding} from '@kitsulan/files/src/metadata/Convertible';

const TIMEOUT_MS = 120_000;

export function encodeWebp(blob: Blob, encoding: WebpEncoding, signal?: AbortSignal): Promise<Uint8Array> {
	return new Promise((resolve, reject) => {
		if (signal?.aborted) {
			reject(signal.reason);
			return;
		}
		const worker = new Worker(
			new URL(/* webpackChunkName: "kitsulan-webp.worker" */ './WebpWorker.ts', import.meta.url),
			{type: 'module'},
		);
		const finish = () => {
			clearTimeout(timer);
			signal?.removeEventListener('abort', abort);
			worker.terminate();
		};
		const abort = () => {
			finish();
			reject(signal?.reason);
		};
		const timer = setTimeout(() => {
			finish();
			reject(new Error('WebP: воркер не ответил'));
		}, TIMEOUT_MS);
		worker.onmessage = (event: MessageEvent<WebpResponse>) => {
			finish();
			if ('webp' in event.data) resolve(event.data.webp);
			else reject(new Error(`WebP: ${event.data.error}`));
		};
		worker.onerror = (event) => {
			finish();
			reject(new Error(`WebP: ${event.message}`));
		};
		signal?.addEventListener('abort', abort, {once: true});
		worker.postMessage({blob, lossless: encoding === 'lossless'} satisfies WebpRequest);
	});
}
