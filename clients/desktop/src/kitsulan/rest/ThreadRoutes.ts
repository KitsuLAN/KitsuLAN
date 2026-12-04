// SPDX-License-Identifier: AGPL-3.0-or-later
// Ветки (Р360): создание из сообщения и без него, ветка по id, участники — REST Fluxer → `ThreadService` ядра.
// Ветка из ответа команды — сразу в память сессии: сообщения в ней найдут своё сообщество до события.

import {threadChannel, threadKindOf, threadMember} from '@app/kitsulan/gateway/translate/Thread';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {ThreadMemberFlags} from '@fluxer/constants/src/ThreadConstants';
import {ArchivedScope, type Thread, ThreadKind, ThreadNotify} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';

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

/** Поле-флаг тела: не задано — undefined. */
function flagOf(request: BridgeRequest, body: Record<string, unknown>, field: string): boolean | undefined {
	const value = body[field];
	if (value === undefined || value === null) return undefined;
	if (typeof value !== 'boolean') throw invalidField(request, field);
	return value;
}

/**
 * Изменить ветку (PATCH канала с id ветки): имя, архив, блокировка, срок, медленный режим, `invitable` —
 * правила проверяет ядро.
 */
export async function updateThread(request: BridgeRequest, threadId: bigint) {
	const body = bodyOf(request);
	if (body.name !== undefined && typeof body.name !== 'string') throw invalidField(request, 'name');
	const minutes = body.auto_archive_duration;
	if (minutes !== undefined && (typeof minutes !== 'number' || !Number.isInteger(minutes))) {
		throw invalidField(request, 'auto_archive_duration');
	}
	const response = await request.api.thread.updateThread(
		{
			threadId,
			name: body.name as string | undefined,
			archived: flagOf(request, body, 'archived'),
			locked: flagOf(request, body, 'locked'),
			autoArchiveMinutes: minutes as number | undefined,
			slowmodeMs: slowmodeOf(request, body),
			invitable: flagOf(request, body, 'invitable'),
		},
		{signal: request.signal},
	);
	return threadChannel(observed(request, response.thread));
}

/** Удалить ветку (DELETE канала с id ветки) — модератору. */
export async function deleteThread(request: BridgeRequest, threadId: bigint, thread: Thread) {
	await request.api.thread.deleteThread({threadId}, {signal: request.signal});
	return threadChannel(thread);
}

/**
 * Архивные ветки канала: страница Fluxer — `before` (момент ухода в архив, ISO; у своих приватных — id
 * ветки) и `limit`; ответ — ветки, своё участие в них и есть ли ещё.
 */
async function archivedThreads(request: BridgeRequest, scope: ArchivedScope) {
	const before = request.query.get('before');
	const limit = Number(request.query.get('limit') ?? 0);
	let beforeMs = 0n;
	let beforeThreadId = 0n;
	if (before !== null && before !== '') {
		if (scope === ArchivedScope.JOINED_PRIVATE) beforeThreadId = snowflake(before);
		else {
			const ms = Date.parse(before);
			if (Number.isNaN(ms)) throw invalidField(request, 'before');
			beforeMs = BigInt(ms);
		}
	}
	const response = await request.api.thread.listArchivedThreads(
		{
			channelId: snowflake(request.params.channel_id),
			scope,
			beforeMs,
			beforeThreadId,
			limit: Number.isInteger(limit) && limit > 0 ? limit : 0,
		},
		{signal: request.signal},
	);
	const gateway = requireGateway(request);
	for (const thread of response.threads) gateway.threadObserved(thread);
	return {
		threads: response.threads.map(threadChannel),
		members: response.threads.flatMap((thread) =>
			thread.selfMember !== undefined ? [threadMember(thread.selfMember)] : [],
		),
		has_more: response.hasMore,
	};
}

/** Уведомления ветки Fluxer (флаги участника) → уровень ядра; без флага — как у канала. */
function notifyOf(flags: unknown): ThreadNotify | undefined {
	if (flags === undefined || flags === null) return undefined;
	if (typeof flags !== 'number') return undefined;
	if ((flags & ThreadMemberFlags.ALL_MESSAGES) !== 0) return ThreadNotify.ALL;
	if ((flags & ThreadMemberFlags.ONLY_MENTIONS) !== 0) return ThreadNotify.MENTIONS;
	if ((flags & ThreadMemberFlags.NO_MESSAGES) !== 0) return ThreadNotify.NONE;
	return ThreadNotify.UNSPECIFIED;
}

/** Заглушка до момента (`mute_config.end_time`, ISO); null — пока не снимут. */
function mutedUntilOf(request: BridgeRequest, config: unknown): bigint | undefined {
	if (config === undefined) return undefined;
	if (config === null) return 0n;
	const end = (config as {end_time?: unknown}).end_time;
	if (end === null || end === undefined) return 0n;
	const ms = typeof end === 'string' ? Date.parse(end) : Number.NaN;
	if (Number.isNaN(ms)) throw invalidField(request, 'mute_config');
	return BigInt(ms);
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

	route('GET', '/channels/:channel_id/threads/archived/public', (request) =>
		archivedThreads(request, ArchivedScope.PUBLIC),
	),
	route('GET', '/channels/:channel_id/threads/archived/private', (request) =>
		archivedThreads(request, ArchivedScope.PRIVATE),
	),
	route('GET', '/channels/:channel_id/users/@me/threads/archived/private', (request) =>
		archivedThreads(request, ArchivedScope.JOINED_PRIVATE),
	),

	/** Свои уведомления ветки: уровень (флаги Fluxer) и заглушка. */
	route('PATCH', '/channels/:channel_id/thread-members/@me/settings', async (request) => {
		const body = bodyOf(request);
		const response = await request.api.thread.updateThreadMemberSettings(
			{
				threadId: snowflake(request.params.channel_id),
				notify: notifyOf(body.flags),
				muted: flagOf(request, body, 'muted'),
				mutedUntilMs: mutedUntilOf(request, body.mute_config),
			},
			{signal: request.signal},
		);
		if (response.member === undefined) return undefined;
		return threadMember(response.member);
	}),

	/** Ветки канала по имени: страница Fluxer — `limit` и `offset`, `archived` — только архивные или нет. */
	route('GET', '/channels/:channel_id/threads/search', async (request) => {
		const archived = request.query.get('archived');
		const response = await request.api.thread.searchThreads(
			{
				channelId: snowflake(request.params.channel_id),
				name: request.query.get('name') ?? '',
				archived: archived === 'true' ? true : archived === 'false' ? false : undefined,
				limit: Number(request.query.get('limit') ?? 0) || 0,
				offset: Number(request.query.get('offset') ?? 0) || 0,
			},
			{signal: request.signal},
		);
		const gateway = requireGateway(request);
		for (const thread of response.threads) gateway.threadObserved(thread);
		return {
			threads: response.threads.map(threadChannel),
			members: response.threads.flatMap((thread) =>
				thread.selfMember !== undefined ? [threadMember(thread.selfMember)] : [],
			),
			has_more: response.hasMore,
			total_results: response.total,
		};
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
