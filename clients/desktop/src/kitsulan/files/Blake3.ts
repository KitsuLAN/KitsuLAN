// SPDX-License-Identifier: AGPL-3.0-or-later
// BLAKE3 файла в отдельном воркере (Ш6б): адрес файла в Kitsunebi до загрузки.

import type {Blake3Request, Blake3Response} from '@app/kitsulan/files/Blake3Worker';

export function blake3Hex(blob: Blob, signal?: AbortSignal): Promise<string> {
	return new Promise((resolve, reject) => {
		if (signal?.aborted) {
			reject(signal.reason);
			return;
		}
		const worker = new Worker(
			new URL(/* webpackChunkName: "kitsulan-blake3.worker" */ './Blake3Worker.ts', import.meta.url),
			{type: 'module'},
		);
		const finish = () => {
			signal?.removeEventListener('abort', abort);
			worker.terminate();
		};
		const abort = () => {
			finish();
			reject(signal?.reason);
		};
		worker.onmessage = (event: MessageEvent<Blake3Response>) => {
			finish();
			if ('hex' in event.data) resolve(event.data.hex);
			else reject(new Error(`BLAKE3: ${event.data.error}`));
		};
		worker.onerror = (event) => {
			finish();
			reject(new Error(`BLAKE3: ${event.message}`));
		};
		signal?.addEventListener('abort', abort, {once: true});
		worker.postMessage({blob} satisfies Blake3Request);
	});
}
