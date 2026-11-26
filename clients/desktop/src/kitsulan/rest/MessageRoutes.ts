// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения: история, отправка, правка, удаление — REST Fluxer → MessageService (шаг 5.2b).

import {wireMessage, wireMessagesNewestFirst} from '@app/kitsulan/gateway/translate/Message';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeGateway, type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {MessageReferenceTypes} from '@fluxer/constants/src/ChannelConstants';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import type {GetHistoryRequest, Message} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

interface ChannelTarget {
	readonly guildId: bigint;
	readonly channelId: bigint;
	readonly gateway: BridgeGateway;
}

/**
 * Гильдия канала — из сессии шлюза (у личного канала 0): команды ядра несут её всегда. Канала,
 * которого сессия не знает, для Fluxer нет — как и до READY.
 */
function channelTarget(request: BridgeRequest): ChannelTarget {
	const channelId = snowflake(request.params.channel_id);
	const gateway = request.gateway;
	const guildId = gateway?.guildOf(channelId);
	if (gateway === null || guildId === undefined) {
		throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_CHANNEL, 'Канал не найден');
	}
	return {guildId, channelId, gateway};
}

const notYet = (request: BridgeRequest, message: string) =>
	fluxerError(request.method, request.path, 501, APIErrorCodes.NOT_IMPLEMENTED, message);

function sent(request: BridgeRequest, message: Message | undefined, target: ChannelTarget): WireMessage {
	if (message === undefined) {
		const code = APIErrorCodes.INTERNAL_SERVER_ERROR;
		throw fluxerError(request.method, request.path, 502, code, 'Ядро не вернуло сообщение');
	}
	return wireMessage(message, {users: [], members: []}, target.gateway.translateContext());
}

// Окно истории у Fluxer — один из `around`, `before`, `after`; ни одного — последние сообщения.
function anchor(query: URLSearchParams): GetHistoryRequest['anchor'] {
	const around = query.get('around');
	if (around) return {case: 'aroundId', value: snowflake(around)};
	const before = query.get('before');
	if (before) return {case: 'beforeId', value: snowflake(before)};
	const after = query.get('after');
	if (after) return {case: 'afterId', value: snowflake(after)};
	return {case: undefined};
}

type Body = Record<string, unknown>;
const field = (body: unknown, key: string): unknown => (body as Body | null)?.[key];

// Отправка у Fluxer — JSON или (с файлами) multipart; файлы до Ш6 спрятаны (Р67).
function sendBody(request: BridgeRequest): Body {
	if (typeof FormData !== 'undefined' && request.body instanceof FormData) {
		throw notYet(request, 'Отправка файлов появится позже');
	}
	const body = (request.body ?? {}) as Body;
	const attachments = field(body, 'attachments');
	if (Array.isArray(attachments) && attachments.length > 0) throw notYet(request, 'Отправка файлов появится позже');
	return body;
}

/**
 * Личный канал: ядро отказывает, если общих гильдий нет или кто-то кого-то заблокировал, и не
 * говорит, что именно (Р50). Fluxer на этот код показывает «сообщение не доставлено».
 */
function undelivered(request: BridgeRequest, target: ChannelTarget, error: unknown): unknown {
	if (target.guildId !== 0n || !(error instanceof ConnectError) || error.code !== Code.PermissionDenied) return error;
	const code = APIErrorCodes.CANNOT_SEND_MESSAGES_TO_USER;
	return fluxerError(request.method, request.path, 403, code, 'Сообщение не доставлено');
}

export const MESSAGE_ROUTES: ReadonlyArray<Route> = [
	/** История идёт по возрастанию id, Fluxer ждёт новые первыми. `pts` ответа — ядру. */
	route('GET', '/channels/:channel_id/messages', async (request) => {
		const target = channelTarget(request);
		const limit = Number(request.query.get('limit') ?? 0);
		const response = await request.api.message.getHistory(
			{
				guildId: target.guildId,
				channelId: target.channelId,
				anchor: anchor(request.query),
				limit: Number.isFinite(limit) && limit > 0 ? limit : 0,
			},
			{signal: request.signal},
		);
		if (response.state !== undefined) {
			target.gateway.historyLoaded(target.guildId, target.channelId, response.state.pts);
		}
		return wireMessagesNewestFirst(response.messages, response, target.gateway.translateContext());
	}),

	/**
	 * Nonce ядра — ключ идемпотентности навсегда, поэтому свой и случайный: nonce Fluxer точен до
	 * миллисекунды. Повтор с тем же nonce Fluxer получает тот же свой (`outgoingNonce`).
	 * Стикеры, TTS, флаги и allowed_mentions ядро не знает — не передаются.
	 */
	route('POST', '/channels/:channel_id/messages', async (request) => {
		const target = channelTarget(request);
		const body = sendBody(request);
		const reference = field(body, 'message_reference') as {message_id?: unknown; type?: unknown} | undefined;
		if (reference?.type === MessageReferenceTypes.FORWARD) throw notYet(request, 'Пересылка появится позже');
		const content = field(body, 'content');
		const nonce = field(body, 'nonce');
		const response = await request.api.message
			.sendMessage(
				{
					guildId: target.guildId,
					channelId: target.channelId,
					content: typeof content === 'string' ? content : '',
					nonce: target.gateway.outgoingNonce(typeof nonce === 'string' ? nonce : undefined),
					replyToId: snowflake(reference?.message_id),
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw undelivered(request, target, error);
			});
		return sent(request, response.message, target);
	}),

	/** Правка — только текст; время действия — сейчас (офлайн-очереди пока нет). */
	route('PATCH', '/channels/:channel_id/messages/:message_id', async (request) => {
		const target = channelTarget(request);
		const content = field(request.body, 'content');
		if (typeof content !== 'string') throw notYet(request, 'Пока меняется только текст сообщения');
		const response = await request.api.message.editMessage(
			{
				guildId: target.guildId,
				channelId: target.channelId,
				messageId: snowflake(request.params.message_id),
				content,
				issuedAtMs: BigInt(Date.now()),
			},
			{signal: request.signal},
		);
		// `applied: false` — правка старше уже применённой; в ответе текущее сообщение.
		return sent(request, response.message, target);
	}),

	/** «Печатает…» уходит кадром шлюза, а не командой; частоту держит ядро. */
	route('POST', '/channels/:channel_id/typing', async (request) => {
		const target = channelTarget(request);
		target.gateway.startTyping(target.guildId, target.channelId);
		return undefined;
	}),

	route('DELETE', '/channels/:channel_id/messages/:message_id', async (request) => {
		const target = channelTarget(request);
		await request.api.message.deleteMessages(
			{guildId: target.guildId, channelId: target.channelId, messageIds: [snowflake(request.params.message_id)]},
			{signal: request.signal},
		);
		return undefined;
	}),
];
