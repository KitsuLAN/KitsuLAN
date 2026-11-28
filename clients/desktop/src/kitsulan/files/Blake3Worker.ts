// SPDX-License-Identifier: AGPL-3.0-or-later
// Воркер BLAKE3 файла (Ш6б, Р214): хеш ядра клиента (Rust, WASM) по частям файла — гигабайты не
// держатся в памяти и не морозят окно.

import {resolveWorkerAssetUrl} from '@app/features/platform/utils/WorkerAssetUrl';
import initCore, {Blake3} from '@pkgs/kitsulan_client_core/kitsulan_client_core';
import coreWasmUrl from '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm';

declare const self: DedicatedWorkerGlobalScope;

export interface Blake3Request {
	readonly blob: Blob;
}

export type Blake3Response = {readonly hex: string} | {readonly error: string};

let ready: Promise<unknown> | null = null;

async function hash(blob: Blob): Promise<string> {
	ready ??= initCore({module_or_path: resolveWorkerAssetUrl(coreWasmUrl)});
	await ready;
	const hasher = new Blake3();
	try {
		const reader = blob.stream().getReader();
		for (;;) {
			const {done, value} = await reader.read();
			if (done) break;
			hasher.update(value);
		}
		return Array.from(hasher.finalize(), (byte) => byte.toString(16).padStart(2, '0')).join('');
	} finally {
		hasher.free();
	}
}

self.addEventListener('message', (event: MessageEvent<Blake3Request>) => {
	hash(event.data.blob).then(
		(hex) => self.postMessage({hex} satisfies Blake3Response),
		(error: unknown) =>
			self.postMessage({error: error instanceof Error ? error.message : String(error)} satisfies Blake3Response),
	);
});
