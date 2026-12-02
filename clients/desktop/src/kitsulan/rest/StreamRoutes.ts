// SPDX-License-Identifier: AGPL-3.0-or-later
// Превью показа экрана (Ш7г): REST превью Fluxer → `VoiceService` ядра. Fluxer просит адрес загрузки,
// кладёт на него JPEG методом PUT и читает превью по ключу стрима (`сообщество:канал:подключение`,
// `dm:канал:подключение`). Адрес загрузки — путь того же моста: кадр уходит командой, а не файлом.

import {parseStreamKey} from '@app/features/voice/components/StreamKeys';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import type {MessageInitShape} from '@bufbuild/protobuf';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import type {StreamRefSchema} from '@kitsulan/proto/kitsulan/voice/v1/voice_pb';

/** Предел кадра у ядра (`Kitsulan.Voice.Connections`): 256 КиБ. */
const MAX_PREVIEW_BYTES = 256 * 1024;
/** Сколько Fluxer держит адрес загрузки: путь моста не истекает, просто просим чаще не спрашивать. */
const UPLOAD_URL_TTL_S = 300;

function stream(request: BridgeRequest): MessageInitShape<typeof StreamRefSchema> {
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
			await request.api.voice.putStreamPreview({stream: stream(request), image: await imageBytes(request.body)});
			return undefined;
		},
		{ownSession: true},
	),

	route('GET', '/streams/:stream_key/preview', async (request) => {
		const {image} = await request.api.voice.getStreamPreview({stream: stream(request)});
		return image.slice().buffer;
	}),
];
