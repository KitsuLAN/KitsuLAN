// SPDX-License-Identifier: AGPL-3.0-or-later
// Превью показа экрана (Ш7г): REST превью Fluxer → `VoiceService` ядра. Fluxer просит адрес загрузки,
// кладёт на него JPEG методом PUT и читает превью по ключу стрима (`сообщество:канал:подключение`,
// `dm:канал:подключение`). Адрес загрузки — путь того же моста: кадр уходит командой, а не файлом.

import PrivacyPreferences from '@app/features/user/state/PrivacyPreferences';
import {CallE2EE} from '@app/kitsulan/voice/e2ee/CallE2EE';
import {parseStreamKey} from '@app/features/voice/components/StreamKeys';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, requireGateway, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';

/** Предел кадра у ядра (`Kitsulan.Voice.Connections`): 256 КиБ. */
const MAX_PREVIEW_BYTES = 256 * 1024;
/** Сколько Fluxer держит адрес загрузки: путь моста не истекает, просто просим чаще не спрашивать. */
const UPLOAD_URL_TTL_S = 300;

function missing(request: BridgeRequest) {
	return fluxerError(request.method, request.path, 404, APIErrorCodes.NOT_FOUND, 'Превью недоступно');
}

function stream(request: BridgeRequest) {
	const parsed = parseStreamKey(request.params.stream_key);
	if (parsed === null || parsed.channelId === null) {
		throw fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, 'Неверный ключ стрима');
	}
	return {
		guildId: parsed.guildId === null ? 0n : snowflake(parsed.guildId),
		channelId: snowflake(parsed.channelId),
		connectionId: snowflake(parsed.connectionId),
	};
}

/** Тело PUT: Fluxer шлёт Blob; на всякий случай — и байты. */
async function imageBytes(body: unknown): Promise<Uint8Array> {
	if (body instanceof Blob) return new Uint8Array(await body.arrayBuffer());
	if (body instanceof ArrayBuffer) return new Uint8Array(body);
	if (ArrayBuffer.isView(body)) return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
	return new Uint8Array();
}

function encrypted(request: BridgeRequest, ref: ReturnType<typeof stream>): boolean {
	if (ref.guildId === 0n) return true;
	const channel = requireGateway(request).translateContext().channel(ref.channelId);
	if (!channel) throw missing(request);
	return channel.e2ee;
}

export const STREAM_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/streams/:stream_key/preview/upload-url', async (request) => {
		stream(request);
		const expiresAt = new Date(Date.now() + UPLOAD_URL_TTL_S * 1000);
		return {
			upload_url: `/streams/${encodeURIComponent(request.params.stream_key)}/preview`,
			method: 'PUT',
			content_type: 'image/jpeg',
			expires_at: expiresAt.toISOString(),
			expires_in: UPLOAD_URL_TTL_S,
			max_bytes: MAX_PREVIEW_BYTES,
		};
	}),

	// Fluxer кладёт кадр как на подписанный адрес — без сессии; команде она нужна (`ownSession`).
	route(
		'PUT',
		'/streams/:stream_key/preview',
		async (request) => {
			const ref = stream(request);
			const image = await imageBytes(request.body);
			const sealed = encrypted(request, ref);
			const packet = sealed ? await CallE2EE.preview(ref, ref.connectionId, image) : null;
			if ((sealed && !packet) || (!sealed && CallE2EE.inCall) || PrivacyPreferences.getDisableStreamPreviews()) {
				throw missing(request);
			}
			await request.api.voice.putStreamPreview(
				packet ? {stream: ref, encryptedImage: packet.image, epoch: packet.epoch} : {stream: ref, image},
				{signal: request.signal},
			);
			return undefined;
		},
		{ownSession: true},
	),

	route('DELETE', '/streams/:stream_key/preview', async (request) => {
		await request.api.voice.putStreamPreview({stream: stream(request), clear: true});
		return undefined;
	}),

	route('GET', '/streams/:stream_key/preview', async (request) => {
		const ref = stream(request);
		const sealed = encrypted(request, ref);
		const viewerConnectionId = sealed ? CallE2EE.previewConnection(ref) : 0n;
		if (sealed && !viewerConnectionId) throw missing(request);
		const frame = await request.api.voice.getStreamPreview({stream: ref, viewerConnectionId}, {signal: request.signal});
		if (!sealed && frame.image.length) return frame.image.slice().buffer;
		if (!sealed || !frame.encryptedImage.length) throw missing(request);
		const packet = await CallE2EE.preview(ref, ref.connectionId, frame.encryptedImage, frame.epoch);
		if (!packet) throw missing(request);
		return packet.image.slice().buffer;
	}),
];
