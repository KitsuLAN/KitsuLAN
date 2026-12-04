// SPDX-License-Identifier: AGPL-3.0-or-later
// Ветки (Р360): создание из сообщения и без него, ветка по id, участники — REST Fluxer → `ThreadService` ядра.
// Ветка из ответа команды — сразу в память сессии: сообщения в ней найдут своё сообщество до события.

import {threadChannel, threadKindOf} from '@app/kitsulan/gateway/translate/Thread';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {type Thread, ThreadKind} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';

/** Тело запроса Fluxer — объект; иное — пустой. */
const bodyOf = (request: BridgeRequest): Record<string, unknown> =>
	typeof request.body === 'object' && request.body !== null ? (request.body as Record<string, unknown>) : {};

/** Имя ветки: строка; длину проверит ядро. */
function nameOf(request: BridgeRequest, body: Record<string, unknown>): string {
	if (typeof body.name !== 'string') throw invalidField(request, 'name');
	return body.name;
}

/** Срок автоархива в минутах; не задан — значение по умолчанию (0). */
function autoArchiveOf(request: BridgeRequest, body: Record<string, unknown>): number {
	const value = body.auto_archive_duration;
	if (value === undefined || value === null) return 0;
	if (typeof value !== 'number' || !Number.isInteger(value)) throw invalidField(request, 'auto_archive_duration');
	return value;
}

/** Медленный режим ветки — секунды Fluxer → мс ядра; не задан — по умолчанию. */
function slowmodeOf(request: BridgeRequest, body: Record<string, unknown>): number | undefined {
	const value = body.rate_limit_per_user;
	if (value === undefined || value === null) return undefined;
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
		throw invalidField(request, 'rate_limit_per_user');
	}
	return value * 1000;
}

function observed(request: BridgeRequest, thread: Thread | undefined): Thread {
	if (thread === undefined) {
		throw fluxerError(request.method, request.path, 502, APIErrorCodes.INTERNAL_SERVER_ERROR, 'Ядро не вернуло ветку');
	}
	requireGateway(request).threadObserved(thread);
	return thread;
}

/** Пользователь пути: `@me` — сам. */
const userOf = (request: BridgeRequest): bigint | null =>
	request.params.user_id === '@me' ? null : snowflake(request.params.user_id);

export const THREAD_ROUTES: ReadonlyArray<Route> = [
	/** Ветка из сообщения канала: id ветки — id сообщения. */
	route('POST', '/channels/:channel_id/messages/:message_id/threads', async (request) => {
		const body = bodyOf(request);
		const response = await request.api.thread.createThread(
			{
				channelId: snowflake(request.params.channel_id),
				messageId: snowflake(request.params.message_id),
				name: nameOf(request, body),
				autoArchiveMinutes: autoArchiveOf(request, body),
				slowmodeMs: slowmodeOf(request, body),
			},
			{signal: request.signal},
		);
		return threadChannel(observed(request, response.thread));
	}),

	/** Ветка без сообщения: публичная или приватная (в новостном канале — ветка новостей). */
	route('POST', '/channels/:channel_id/threads', async (request) => {
		const body = bodyOf(request);
		const kind = body.type === undefined ? ThreadKind.PUBLIC : threadKindOf(body.type);
		if (kind === undefined) throw invalidField(request, 'type');
		if (body.invitable !== undefined && typeof body.invitable !== 'boolean') throw invalidField(request, 'invitable');
		const response = await request.api.thread.createThread(
			{
				channelId: snowflake(request.params.channel_id),
				name: nameOf(request, body),
				kind,
				autoArchiveMinutes: autoArchiveOf(request, body),
				slowmodeMs: slowmodeOf(request, body),
				invitable: body.type === ChannelTypes.PRIVATE_THREAD ? (body.invitable as boolean | undefined) : undefined,
			},
			{signal: request.signal},
		);
		return threadChannel(observed(request, response.thread));
	}),

	/** Канал по id — у Fluxer так запрашивают ветку, которой нет в памяти клиента. */
	route('GET', '/channels/:channel_id', async (request) => {
		const response = await request.api.thread.getThread(
			{threadId: snowflake(request.params.channel_id)},
			{signal: request.signal},
		);
		return threadChannel(observed(request, response.thread));
	}),

	/** Вступить или добавить участника. */
	route('PUT', '/channels/:channel_id/thread-members/:user_id', async (request) => {
		const threadId = snowflake(request.params.channel_id);
		const userId = userOf(request);
		if (userId === null) await request.api.thread.joinThread({threadId}, {signal: request.signal});
		else await request.api.thread.addThreadMember({threadId, userId}, {signal: request.signal});
		return undefined;
	}),

	/** Выйти или убрать участника. */
	route('DELETE', '/channels/:channel_id/thread-members/:user_id', async (request) => {
		const threadId = snowflake(request.params.channel_id);
		const userId = userOf(request);
		if (userId === null) await request.api.thread.leaveThread({threadId}, {signal: request.signal});
		else await request.api.thread.removeThreadMember({threadId, userId}, {signal: request.signal});
		return undefined;
	}),
];
