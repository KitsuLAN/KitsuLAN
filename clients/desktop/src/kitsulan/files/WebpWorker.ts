// SPDX-License-Identifier: AGPL-3.0-or-later
// Воркер перевода картинки в WebP (Р213). Разбирает браузер — с поворотом из EXIF, поэтому WebP уже
// стоит как надо и метаданных у него нет; кодирует libwebp Fluxer (WASM): canvas в Safari WebP не
// кодирует.

import {ensureLibWebpReady, openWebpFrameSink} from '@app/features/platform/workers/LibWebpWorker';

declare const self: DedicatedWorkerGlobalScope;

export interface WebpRequest {
	readonly blob: Blob;
	readonly lossless: boolean;
}

export type WebpResponse = {readonly webp: Uint8Array} | {readonly error: string};

// Больше — не переводим: столько пикселей в памяти воркера и холст Safari не вытянут.
const MAX_PIXELS = 50_000_000;
// Фото — с потерями, но на глаз без них; без потерь `quality` — усилие сжатия.
const LOSSY_QUALITY = 90;
const LOSSLESS_EFFORT = 75;
const METHOD = 4;

async function encode({blob, lossless}: WebpRequest): Promise<Uint8Array> {
	const bitmap = await createImageBitmap(blob, {imageOrientation: 'from-image'});
	try {
		const {width, height} = bitmap;
		if (width * height > MAX_PIXELS) throw new Error(`картинка ${width}×${height} слишком велика`);
		const canvas = new OffscreenCanvas(width, height);
		const context = canvas.getContext('2d');
		if (context === null) throw new Error('нет холста 2D');
		context.drawImage(bitmap, 0, 0);
		const rgba = new Uint8Array(context.getImageData(0, 0, width, height).data.buffer);
		await ensureLibWebpReady();
		const quality = lossless ? LOSSLESS_EFFORT : LOSSY_QUALITY;
		const sink = openWebpFrameSink(width, height, 0, {quality, method: METHOD, lossless});
		try {
			sink.add(rgba, 0);
			return sink.finish();
		} finally {
			sink.close();
		}
	} finally {
		bitmap.close();
	}
}

self.addEventListener('message', (event: MessageEvent<WebpRequest>) => {
	encode(event.data).then(
		(webp) => self.postMessage({webp} satisfies WebpResponse, [webp.buffer]),
		(error: unknown) =>
			self.postMessage({error: error instanceof Error ? error.message : String(error)} satisfies WebpResponse),
	);
});
