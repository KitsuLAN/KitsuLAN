// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения: история, отправка, правка, удаление — REST Fluxer → MessageService (шаг 5.2b);
// реакции и закрепы — шаг 5.2в, часть 6 (Р75).

import {NOTIFICATION_NSFW} from '@app/kitsulan/push/NotificationFlags';
import type {BulkDeleteMyMessagesFilter} from '@app/features/user/commands/UserCommands';
import {KitsulanErrorCodes} from '@app/kitsulan/ErrorCodes';
import {knownMessage, restoreThreadCursor} from '@app/kitsulan/gateway/MessageWindow';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {threadStarterMessage, wireMessage, wireMessagesNewestFirst} from '@app/kitsulan/gateway/translate/Message';
import {readMultipart, ticketsFor, uploadFiles} from '@app/kitsulan/rest/AttachmentRoutes';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {bytesOfHex, id, snowflake, userPartial} from '@app/kitsulan/rest/Convert';
import {
	type BridgeGateway,
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import {mutate} from '@app/kitsulan/rest/Mutations';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {MessageAttachmentFlags, MessageFlags, MessageReferenceTypes} from '@fluxer/constants/src/ChannelConstants';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import {ErrorCode, ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {
	AddReactionRequestSchema,
	AddReactionResponseSchema,
	ClearReactionsRequestSchema,
	ClearReactionsResponseSchema,
	DeleteAttachmentRequestSchema,
	DeleteAttachmentResponseSchema,
	DeleteMessagesRequestSchema,
	DeleteMessagesResponseSchema,
	type EditAttachmentRequest,
	EditAttachmentRequestSchema,
	EditAttachmentResponseSchema,
	EditMessageRequestSchema,
	EditMessageResponseSchema,
	type GetHistoryRequest,
	type Message,
	PinMessageRequestSchema,
	PinMessageResponseSchema,
	RemoveReactionRequestSchema,
	RemoveReactionResponseSchema,
	SendMessageRequestSchema,
	SendMessageResponseSchema,
	SuppressEmbedsRequestSchema,
	SuppressEmbedsResponseSchema,
	UnpinMessageRequestSchema,
	UnpinMessageResponseSchema,
} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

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

/** `sticker_ids` Fluxer (Р292): нет — пусто. */
function stickerIdsOf(request: BridgeRequest, value: unknown): Array<bigint> {
	if (value === undefined || value === null) return [];
	if (!Array.isArray(value)) throw invalidField(request, 'sticker_ids');
	return value.map((stickerId) => snowflake(stickerId));
}

type AttachmentChange = Omit<EditAttachmentRequest, '$typeName' | '$unknown'>;

/** Какое вложение убрать (Р352): номер у ядра и файл на этом месте — ядро сверит его. */
interface AttachmentRemoval {
	readonly index: number;
	readonly blake3: Uint8Array;
}

/** Номер вложения у ядра — из id: `id` сообщения + номер (`translate/Message`). */
const attachmentIndex = (attachmentId: string, messageId: bigint): number =>
	Number(snowflake(attachmentId) - messageId);

/**
 * Вложения в правке Fluxer — весь список сообщения: `{id}` — оставить, с `description` или `flags` —
 * поменять подпись или спойлер («Изменить замещающий текст», Р290). Изменённые сверх того, что Fluxer
 * уже показывает, — команды ядра `EditAttachment`; которых в списке нет — `DeleteAttachment` (Р352), с
 * конца: номера оставшихся не сдвигаются. Новых файлов в правке у ядра нет — Fluxer их и не шлёт.
 */
function attachmentChanges(
	request: BridgeRequest,
	channelId: bigint,
	messageId: bigint,
	known: WireMessage | undefined,
	value: unknown,
): {changes: Array<AttachmentChange>; removed: Array<AttachmentRemoval>} {
	if (!Array.isArray(value)) throw invalidField(request, 'attachments');
	const current = known?.attachments ?? [];
	const listed = new Set<string>();
	const changes: Array<AttachmentChange> = [];
	for (const entry of value as Array<Body | null>) {
		const attachment = current.find((item) => item.id === String(entry?.id));
		if (entry === null || entry.upload_filename || attachment === undefined || !attachment.content_hash) {
			throw notYet(request, 'Новых файлов при правке у KitsuLAN нет');
		}
		listed.add(attachment.id);
		const spoiler =
			typeof entry.flags === 'number' ? (entry.flags & MessageAttachmentFlags.IS_SPOILER) !== 0 : undefined;
		const description =
			typeof entry.description === 'string' || entry.description === null ? (entry.description ?? '') : undefined;
		const wasSpoiler = ((attachment.flags ?? 0) & MessageAttachmentFlags.IS_SPOILER) !== 0;
		const change = {
			...(spoiler !== undefined && spoiler !== wasSpoiler && {spoiler}),
			...(description !== undefined && description !== (attachment.description ?? '') && {description}),
		};
		if (Object.keys(change).length === 0) continue;
		changes.push({
			channelId,
			messageId,
			index: attachmentIndex(attachment.id, messageId),
			blake3: bytesOfHex(attachment.content_hash),
			...change,
		});
	}
	const removed = current
		.filter((attachment) => !listed.has(attachment.id) && attachment.content_hash)
		.map((attachment) => ({
			index: attachmentIndex(attachment.id, messageId),
			blake3: bytesOfHex(attachment.content_hash ?? ''),
		}))
		.sort((a, b) => b.index - a.index);
	return {changes, removed};
}

/**
 * Убрать вложение (Р352) — мутацией `DeleteAttachment`. Ответ — сообщение без него; убрали последнее,
 * что было в сообщении, — ядро удалило его целиком, и сообщения в ответе нет.
 */
async function removeAttachment(
	request: BridgeRequest,
	channelId: bigint,
	messageId: bigint,
	removal: AttachmentRemoval,
): Promise<Message | undefined> {
	const response = await mutate(
		request,
		'deleteAttachment',
		DeleteAttachmentRequestSchema,
		{channelId, messageId, ...removal},
		DeleteAttachmentResponseSchema,
	);
	return response.message;
}

async function sent(request: BridgeRequest, message: Message | undefined, target: ChannelTarget): Promise<WireMessage> {
	if (message === undefined) {
		const code = APIErrorCodes.INTERNAL_SERVER_ERROR;
		throw fluxerError(request.method, request.path, 502, code, 'Ядро не вернуло сообщение');
	}
	await ticketsFor(request, [message]);
	return wireMessage(message, {users: [], members: []}, target.gateway.translateContext());
}

// Окно истории у Fluxer — один из `around`, `before`, `after`; ни одного — последние сообщения.
// Из строки запроса (история канала) или из записи тела (пачка предпросмотра).
function anchor(get: (key: 'around' | 'before' | 'after') => unknown): GetHistoryRequest['anchor'] {
	const around = get('around');
	if (around) return {case: 'aroundId', value: snowflake(around)};
	const before = get('before');
	if (before) return {case: 'beforeId', value: snowflake(before)};
	const after = get('after');
	if (after) return {case: 'afterId', value: snowflake(after)};
	return {case: undefined};
}

const positive = (value: unknown): number => {
	const limit = Number(value ?? 0);
	return Number.isFinite(limit) && limit > 0 ? limit : 0;
};

type Body = Record<string, unknown>;
const field = (body: unknown, key: string): unknown => (body as Body | null)?.[key];

/**
 * Отправка у Fluxer — JSON или, с файлами, multipart (Ш6а). Вложения в JSON — уже загруженные файлы
 * Fluxer. Для личной коллекции KitsuLAN передаёт только savedMediaId.
 */
function sendBody(request: BridgeRequest): ReturnType<typeof readMultipart> {
	if (typeof FormData !== 'undefined' && request.body instanceof FormData) return readMultipart(request, request.body);
	const body = (request.body ?? {}) as Body;
	const attachments = field(body, 'attachments');
	if (Array.isArray(attachments) && attachments.length > 0) throw notYet(request, 'Такие вложения появятся позже');
	return {body, files: []};
}

/** `message_reference` Fluxer: ответ или пересылка (`type` FORWARD) с выбором медиа. */
interface Reference {
	readonly message_id?: unknown;
	readonly channel_id?: unknown;
	readonly type?: unknown;
	readonly attachment_ids?: unknown;
	readonly embed_indices?: unknown;
}

function listOf(request: BridgeRequest, value: unknown, name: string): Array<unknown> {
	if (value === undefined || value === null) return [];
	if (!Array.isArray(value)) throw invalidField(request, name);
	return value;
}

/**
 * Пересылка (Р351) — ядру `SendMessage.forward`; комментарий Fluxer шлёт отдельным сообщением. Выбор
 * медиа (просмотр картинки → «Переслать») — id вложений и номера превью, как Fluxer их показывает. Id
 * вложения у ядра — id сообщения + номер (`translate/Message`); превью ядро выбирает по адресу ссылки:
 * адреса — из сообщения в окне Fluxer, у пересылки — из её снимка.
 */
function forwardOf(request: BridgeRequest, reference: Reference) {
	const channelId = snowflake(reference.channel_id);
	const messageId = snowflake(reference.message_id);
	const attachmentIds = listOf(request, reference.attachment_ids, 'message_reference.attachment_ids');
	const embedIndices = listOf(request, reference.embed_indices, 'message_reference.embed_indices');
	const known = embedIndices.length > 0 ? knownMessage(id(channelId), id(messageId)) : undefined;
	const shown = known?.message_snapshots?.[0]?.embeds ?? known?.embeds ?? [];
	return {
		channelId,
		messageId,
		attachmentIndices: attachmentIds.map((attachmentId) => Number(snowflake(attachmentId) - messageId)),
		embedUrls: embedIndices.map((index) => {
			const url = typeof index === 'number' ? shown[index]?.url : undefined;
			if (url === undefined) throw invalidField(request, 'message_reference.embed_indices');
			return url;
		}),
	};
}

/**
 * Личный канал: ядро отказывает, если общих гильдий нет или кто-то кого-то заблокировал, и не
 * говорит, что именно (Р50). Fluxer на этот код показывает «сообщение не доставлено». Общие сообщества
 * запретили личные сообщения (Р364) — своя причина, её код Fluxer ставит общий перевод ошибок.
 */
function undelivered(request: BridgeRequest, target: ChannelTarget, error: unknown): unknown {
	if (target.guildId !== 0n || !(error instanceof ConnectError) || error.code !== Code.PermissionDenied) return error;
	const reason = kitsulanError(error)?.reason;
	if (reason === ErrorReason.SENSITIVE_MEDIA_BLOCKED || reason === ErrorReason.MEMBER_DMS_DISABLED) return error;
	const code = APIErrorCodes.CANNOT_SEND_MESSAGES_TO_USER;
	return fluxerError(request.method, request.path, 403, code, 'Сообщение не доставлено');
}

/** Реакция или закреп: сообщение канала. */
interface MessageTarget extends ChannelTarget {
	readonly messageId: bigint;
}

const messageTarget = (request: BridgeRequest): MessageTarget => ({
	...channelTarget(request),
	messageId: snowflake(request.params.message_id),
});

// Канал знает своего владельца сам (Р90): сообщества в запросах сообщений нет.
const where = (target: MessageTarget) => ({
	channelId: target.channelId,
	messageId: target.messageId,
});

/**
 * Эмодзи из пути Fluxer: Unicode как есть, свой эмодзи сообщества — `имя:id` → `<:имя:id>` ядра
 * (Р292): имя и анимацию ядро возьмёт из сообщества.
 */
function reactionEmojiParam(request: BridgeRequest): string {
	const emoji = request.params.emoji;
	const custom = /^(\w{1,32}):(\d{1,19})$/.exec(emoji);
	return custom === null ? emoji : `<:${custom[1]}:${custom[2]}>`;
}

const limitExceeded = (error: unknown): boolean => kitsulanError(error)?.code === ErrorCode.LIMIT_EXCEEDED;

/** Предел реакций (20 эмодзи) — код Fluxer `MAX_REACTIONS`: он покажет своё окно «слишком много». */
function reactionError(request: BridgeRequest, target: ChannelTarget, error: unknown): unknown {
	if (!limitExceeded(error)) return undelivered(request, target, error);
	return fluxerError(request.method, request.path, 400, APIErrorCodes.MAX_REACTIONS, 'Слишком много реакций');
}

/** Предел закрепов (50 в канале) — у Fluxer такого нет, свой код (`KitsulanErrorCodes`). */
function pinError(request: BridgeRequest, target: ChannelTarget, error: unknown): unknown {
	if (!limitExceeded(error)) return undelivered(request, target, error);
	return fluxerError(request.method, request.path, 400, KitsulanErrorCodes.MAX_PINS, 'В канале уже 50 закреплённых');
}

/**
 * Снять реакцию: свою (`userId` 0) или, с правом управлять сообщениями, чужую (Р294). Отказ ядра —
 * как есть: своя снимается всегда, а чужая в личном канале — не «не доставлено», а нельзя.
 */
async function removeReaction(request: BridgeRequest, userId: bigint): Promise<undefined> {
	const target = messageTarget(request);
	await mutate(
		request,
		'removeReaction',
		RemoveReactionRequestSchema,
		{...where(target), emoji: reactionEmojiParam(request), userId},
		RemoveReactionResponseSchema,
	);
	return undefined;
}

/** Снять все реакции сообщения (`emoji` пусто) или все одним эмодзи (Р294). */
async function clearReactions(request: BridgeRequest, emoji: string): Promise<undefined> {
	const target = messageTarget(request);
	await mutate(
		request,
		'clearReactions',
		ClearReactionsRequestSchema,
		{...where(target), emoji},
		ClearReactionsResponseSchema,
	);
	return undefined;
}

/** Fluxer просит не больше 100 за раз; без `limit` ядро отдаёт 25, как сервер Fluxer. */
const REACTION_USERS_MAX = 100;

const PINS_PAGE = 25;

function inboxPage(request: BridgeRequest) {
	return {beforeId: snowflake(request.query.get('before')), limit: positive(request.query.get('limit'))};
}

async function dismissMentions(request: BridgeRequest, messageIds: Array<bigint>): Promise<void> {
	await request.api.message.dismissMentions({messageIds}, {signal: request.signal});
}

const deletionOptions = (request: BridgeRequest) => ({
	signal: request.signal,
	headers: {'Idempotency-Key': crypto.randomUUID()},
});

export const MESSAGE_ROUTES: ReadonlyArray<Route> = [
	/** Мобильный список ЛС. Снимок для превью, без изменения pts и отметки чтения. */
	route('POST', '/users/@me/preload-messages', async (request) => {
		const channels = field(request.body, 'channels');
		if (!Array.isArray(channels) || channels.length > 100) throw invalidField(request, 'channels');
		const gateway = requireGateway(request);
		const ids = [...new Set(channels.map(snowflake))].filter(
			(id) => id > 0n && gateway.guildOf(id) === 0n,
		);
		const previews: Record<string, WireMessage> = {};
		for (let start = 0; start < ids.length; start += 25) {
			const response = await request.api.message.getHistories(
				{requests: ids.slice(start, start + 25).map((channelId) => ({channelId, limit: 1}))},
				{signal: request.signal},
			);
			const latest = response.channels.flatMap(({result}) =>
				result.case === 'page' ? result.value.messages.slice(-1) : [],
			);
			await ticketsFor(request, latest);
			const context = gateway.translateContext();
			for (const message of latest) {
				previews[id(message.channelId)] = wireMessage(message, response, context);
			}
		}
		return previews;
	}),
	route('POST', '/channels/:channel_id/messages/bulk-delete-mine', async (request) => {
		await request.api.message.deleteMyMessages(
			{scope: {case: 'channelId', value: channelTarget(request).channelId}}, deletionOptions(request),
		);
	}),
	route('POST', '/users/@me/guilds/:guild_id/messages/bulk-delete-mine', async (request) => {
		await request.api.message.deleteMyMessages(
			{scope: {case: 'guildId', value: snowflake(request.params.guild_id)}}, deletionOptions(request),
		);
	}),
	route('POST', '/users/@me/messages/bulk-delete-mine', async (request) => {
		const f = request.body as BulkDeleteMyMessagesFilter;
		if (!f || !['selected', 'inaccessible_only'].includes(f.scope) ||
			!['include_only', 'exclude'].includes(f.guild_filter_mode)) throw invalidField(request, 'filter');
		const includeOnly = f.guild_filter_mode === 'include_only';
		const guildIds = (includeOnly ? f.included_guild_ids : f.excluded_guild_ids).map(snowflake);
		await request.api.message.deleteMyMessages({scope: {case: 'filter', value: {
			formerGuildsOnly: f.scope === 'inaccessible_only',
			includeDms: f.include_dms === true,
			includeGuilds: f.include_guilds === true,
			includeOnly, guildIds,
			startMs: f.start_date === null ? undefined : BigInt(Date.parse(f.start_date)),
			endMs: f.end_date === null ? undefined : BigInt(Date.parse(f.end_date)),
		}}}, deletionOptions(request));
	}),
	route('POST', '/channels/:channel_id/messages/bulk-delete', async (request) => {
		const {channelId} = channelTarget(request);
		const ids = field(request.body, 'messages');
		if (!Array.isArray(ids) || !ids.length || ids.length > 100) throw invalidField(request, 'messages');
		await mutate(request, 'deleteMessages', DeleteMessagesRequestSchema,
			{channelId, messageIds: ids.map(snowflake)}, DeleteMessagesResponseSchema);
	}),
	route('POST', '/channels/:channel_id/messages/clear', async (request) => {
		const {channelId} = channelTarget(request);
		const latest = field(request.body, 'latest');
		if (latest !== null && (typeof latest !== 'number' || !Number.isInteger(latest) || latest < 1 || latest > 100)) {
			throw invalidField(request, 'latest');
		}
		const options = deletionOptions(request);
		const beforeId = BigInt(String(field(request.body, 'before_id') ?? '0'));
		// Только продолжение уже начатой очистки. У первой страницы нет верхней границы.
		for (;;) {
			request.signal?.throwIfAborted();
			try {
				const page = await request.api.message.clearChannelMessages({
					channelId,
					range: latest === null ? {case: 'all', value: true} : {case: 'latest', value: latest},
					includePinned: field(request.body, 'include_pinned') === true,
					beforeId,
				}, options);
				return {deleted_count: page.deletedCount, next_before_id: page.nextBeforeId.toString()};
			} catch (error) {
				const detail = kitsulanError(error);
				if (!beforeId || detail?.code !== ErrorCode.RATE_LIMITED || detail.retryAfterMs <= 0) throw error;
				await new Promise((resolve) => setTimeout(resolve, Number(detail.retryAfterMs)));
			}
		}
	}),
	route('GET', '/users/@me/saved-messages', async (request) => {
		const api = request.api.message;
		if (request.query.get('ids_only') === 'true') {
			const result = await api.getBookmarkIds({}, {signal: request.signal});
			return result.messageIds.map(id);
		}
		const context = requireGateway(request).translateContext();
		const {entries, users} = await api.getBookmarks(inboxPage(request), {signal: request.signal});
		await ticketsFor(request, entries.flatMap((entry) => entry.message ?? []));
		return entries.map(({channelId, messageId, message, members}) => ({
			id: id(messageId),
			channel_id: id(channelId),
			message_id: id(messageId),
			status: message ? 'available' : 'missing_permissions',
			message: message ? wireMessage(message, {users, members}, context) : null,
		}));
	}),
	route('POST', '/users/@me/saved-messages', async (request) => {
		const channelId = snowflake(field(request.body, 'channel_id'));
		const messageId = snowflake(field(request.body, 'message_id'));
		await request.api.message.setBookmark({channelId, messageId, saved: true}, {signal: request.signal});
	}),
	route('DELETE', '/users/@me/saved-messages/:message_id', async (request) => {
		await request.api.message.setBookmark(
			{messageId: snowflake(request.params.message_id), saved: false},
			{signal: request.signal},
		);
	}),
	route('GET', '/users/@me/mentions', async (request) => {
		const context = requireGateway(request).translateContext();
		const guildId = snowflake(request.query.get('guild_id'));
		if (request.query.get('guilds') === 'false' && !guildId) return [];
		const {entries, users} = await request.api.message.getRecentMentions(
			{
				...inboxPage(request),
				guildId,
				excludeEveryone: request.query.get('everyone') === 'false',
				excludeRoles: request.query.get('roles') === 'false',
			},
			{signal: request.signal},
		);
		await ticketsFor(request, entries.flatMap((entry) => entry.message ?? []));
		return entries.flatMap(({message, members}) => message ? [wireMessage(message, {users, members}, context)] : []);
	}),
	route('DELETE', '/users/@me/mentions/:message_id', (request) =>
		dismissMentions(request, [snowflake(request.params.message_id)]),
	),
	route('POST', '/users/@me/mentions/read', (request) => {
		const ids = field(request.body, 'message_ids');
		if (!Array.isArray(ids)) throw invalidField(request, 'message_ids');
		return dismissMentions(request, ids.map(snowflake));
	}),

	/** История идёт по возрастанию id, Fluxer ждёт новые первыми. `pts` ответа — ядру. */
	route('GET', '/channels/:channel_id/messages', async (request) => {
		const target = channelTarget(request);
		const initial = target.gateway.translateContext();
		const guild = initial.guild(target.guildId);
		const includeReadCursor = !guild?.visiting && initial.thread(target.channelId) !== undefined;
		const response = await request.api.message.getHistory(
			{
				visiting: guild?.visiting === true,
				includeReadCursor,
				channelId: target.channelId,
				anchor: anchor((key) => request.query.get(key)),
				limit: positive(request.query.get('limit')),
			},
			{signal: request.signal},
		);
		if (response.state !== undefined) {
			target.gateway.historyLoaded(target.guildId, target.channelId, response.state.pts);
		}
		const starter = response.threadStarter;
		await ticketsFor(request, starter !== undefined ? [...response.messages, starter] : response.messages);
		const context = target.gateway.translateContext();
		// Пока шёл запрос, сессия могла завершить визит или получить новый снимок прав.
		const current = context.guild(target.guildId);
		if ((guild?.visiting && current !== guild) || current?.messageHistoryCutoffMs !== guild?.messageHistoryCutoffMs) return [];
		const messages = wireMessagesNewestFirst(response.messages, response, context);
		// Ветка из сообщения (Р360), страница дошла до её начала: первым — исходное, как у Fluxer.
		const thread = context.thread(target.channelId);
		if (includeReadCursor && thread && initial.selfId === context.selfId && !request.signal?.aborted) {
			restoreThreadCursor(id(target.channelId), response.lastReadMessageId);
		}
		if (thread?.fromMessage === true && !response.hasOlder) {
			messages.push(threadStarterMessage(thread, starter, response, context));
		}
		return messages;
	}),

	/**
	 * Предпросмотр непрочитанного («Входящие») — одной командой `GetHistories`. Отказ по каналу
	 * Fluxer получает пустым списком: отказа по каналу у него нет. `pts` ответа ядру не сообщается:
	 * предпросмотр — снимок мимо кеша сообщений Fluxer, а `historyLoaded` поднял бы `pts` канала, и
	 * события, ещё не дошедшие до открытого канала, ядро сочло бы повтором.
	 */
	route('POST', '/channels/messages/bulk', async (request) => {
		const context = requireGateway(request).translateContext();
		const entries = field(request.body, 'requests');
		if (!Array.isArray(entries)) {
			throw fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, 'Нет списка каналов');
		}
		const response = await request.api.message.getHistories(
			{
				requests: entries.map((entry: unknown) => ({
					channelId: snowflake(field(entry, 'channel_id')),
					anchor: anchor((key) => field(entry, key)),
					limit: positive(field(entry, 'limit')),
				})),
			},
			{signal: request.signal},
		);
		await ticketsFor(
			request,
			response.channels.flatMap((channel) => (channel.result.case === 'page' ? channel.result.value.messages : [])),
		);
		return {
			channels: response.channels.map((channel) => {
				if (channel.result.case !== 'page') return {channel_id: id(channel.channelId), messages: []};
				const page = channel.result.value;
				// Участники — по гильдии канала: переводчик узнаёт их по одному `user_id`.
				const guildId = page.state?.guildId ?? 0n;
				const members = response.members.filter((member) => member.guildId === guildId);
				return {
					channel_id: id(channel.channelId),
					messages: wireMessagesNewestFirst(page.messages, {users: response.users, members}, context),
				};
			}),
		};
	}),

	/**
	 * Nonce ядра — ключ идемпотентности навсегда, поэтому свой и случайный: nonce Fluxer точен до
	 * миллисекунды. Повтор с тем же nonce Fluxer получает тот же свой (`outgoingNonce`).
	 * Из allowed_mentions учитывается только replied_user; у вложений — спойлер и
	 * описание. Пересылка (Р351) — `message_reference` FORWARD → `forward` (`forwardOf`).
	 */
	route('POST', '/channels/:channel_id/messages', async (request) => {
		const target = channelTarget(request);
		const {body, files} = sendBody(request);
		const savedMediaId = snowflake(field(body, 'favorite_meme_id'));
		const reference = field(body, 'message_reference') as Reference | undefined;
		const forward = reference?.type === MessageReferenceTypes.FORWARD ? forwardOf(request, reference) : undefined;
		const content = field(body, 'content');
		const nonce = field(body, 'nonce');
		const replyToId = forward === undefined ? snowflake(reference?.message_id) : 0n;
		const attachments = files.length ? await uploadFiles(request, target.channelId, files) : [];
		const response = await mutate(
			request,
			'sendMessage',
			SendMessageRequestSchema,
			{
				channelId: target.channelId,
				content: typeof content === 'string' ? content : '',
				nonce: target.gateway.outgoingNonce(typeof nonce === 'string' ? nonce : undefined),
				replyToId,
				notificationNsfw: (Number(field(body, 'flags')) & NOTIFICATION_NSFW) !== 0,
				mentionReplyAuthor: replyToId !== 0n && field(field(body, 'allowed_mentions'), 'replied_user') === true,
				attachments,
				savedMediaId,
				forward,
				// Стикеры (Р292): до трёх из сообществ, где автор состоит, — проверит ядро.
				stickerIds: stickerIdsOf(request, field(body, 'sticker_ids')),
			},
			SendMessageResponseSchema,
		).catch((error: unknown) => {
			throw undelivered(request, target, error);
		});
		return sent(request, response.message, target);
	}),

	/**
	 * Правка — текст и сведения о вложениях; время действия — сейчас, мутацией: очередь ядра доставит и
	 * после обрыва. Флаги без текста — «Убрать превью» Fluxer (`SUPPRESS_EMBEDS`): у ядра это своя
	 * команда (Р226). Подпись и спойлер вложения — тоже своя (Р290): Fluxer шлёт их с прежним текстом,
	 * а текст, который не изменился, ядру не уходит — сообщение не помечается изменённым, и модератору
	 * не нужно права править чужой текст.
	 */
	route('PATCH', '/channels/:channel_id/messages/:message_id', async (request) => {
		const target = channelTarget(request);
		const content = field(request.body, 'content');
		const flags = field(request.body, 'flags');
		const attachments = field(request.body, 'attachments');
		if (content === undefined && attachments === undefined && typeof flags === 'number') {
			const response = await mutate(
				request,
				'suppressEmbeds',
				SuppressEmbedsRequestSchema,
				{
					channelId: target.channelId,
					messageId: snowflake(request.params.message_id),
					suppressed: (flags & MessageFlags.SUPPRESS_EMBEDS) !== 0,
				},
				SuppressEmbedsResponseSchema,
			);
			return sent(request, response.message, target);
		}
		if (content !== undefined && typeof content !== 'string') throw invalidField(request, 'content');
		if (content === undefined && attachments === undefined) {
			throw notYet(request, 'Пока меняются только текст и вложения сообщения');
		}
		const messageId = snowflake(request.params.message_id);
		const known = knownMessage(id(target.channelId), id(messageId));
		let message: Message | undefined;
		const edit =
			attachments === undefined
				? {changes: [], removed: []}
				: attachmentChanges(request, target.channelId, messageId, known, attachments);
		if (attachments !== undefined) {
			for (const change of edit.changes) {
				const response = await mutate(
					request,
					'editAttachment',
					EditAttachmentRequestSchema,
					change,
					EditAttachmentResponseSchema,
				);
				message = response.message;
			}
		}
		if (typeof content === 'string' && content !== known?.content) {
			const response = await mutate(
				request,
				'editMessage',
				EditMessageRequestSchema,
				{channelId: target.channelId, messageId, content, issuedAtMs: BigInt(Date.now())},
				EditMessageResponseSchema,
			);
			// `applied: false` — правка старше уже применённой; в ответе текущее сообщение.
			message = response.message;
		}
		for (const removal of edit.removed) {
			message = await removeAttachment(request, target.channelId, messageId, removal);
		}
		if (message === undefined && known !== undefined) return known;
		return sent(request, message, target);
	}),

	/**
	 * «Печатает…» уходит кадром шлюза, а не командой; частоту держит ядро. При экономии трафика своё
	 * «печатает…» не уходит (Р367).
	 */
	route('POST', '/channels/:channel_id/typing', async (request) => {
		if (PassiveMode.on) return undefined;
		const target = channelTarget(request);
		target.gateway.startTyping(target.guildId, target.channelId);
		return undefined;
	}),

	/**
	 * Убрать вложение (Р352): кнопка у своего файла и в просмотре. Файл на этом месте — из сообщения в окне
	 * Fluxer: ядро сверяет его, чтобы не убрать другой, если номера уже сдвинулись.
	 */
	route('DELETE', '/channels/:channel_id/messages/:message_id/attachments/:attachment_id', async (request) => {
		const target = messageTarget(request);
		const attachmentId = request.params.attachment_id;
		const known = knownMessage(id(target.channelId), id(target.messageId));
		const attachment = known?.attachments?.find((item) => item.id === attachmentId);
		if (!attachment?.content_hash) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_MESSAGE, 'Вложения нет');
		}
		await removeAttachment(request, target.channelId, target.messageId, {
			index: attachmentIndex(attachmentId, target.messageId),
			blake3: bytesOfHex(attachment.content_hash),
		});
		return undefined;
	}),

	// Идём назад от первой страницы, чтобы не удалить заметки, добавленные во время очистки.
	route('POST', '/channels/:channel_id/messages/purge', async (request) => {
		const {gateway, channelId} = channelTarget(request);
		if (channelId !== gateway.translateContext().selfId) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_CHANNEL, 'Канал не найден');
		}
		let deleted = 0;
		let cursor: GetHistoryRequest['anchor'] = {case: undefined};
		for (;;) {
			const page = await request.api.message.getHistory(
				{channelId, anchor: cursor, limit: 100},
				{signal: request.signal},
			);
			if (!page.messages.length) break;
			const messageIds = page.messages.map((message) => message.messageId);
			const result = await mutate(
				request,
				'deleteMessages',
				DeleteMessagesRequestSchema,
				{channelId, messageIds},
				DeleteMessagesResponseSchema,
			);
			if (result.pts !== 0n) deleted += messageIds.length;
			if (!page.hasOlder) break;
			cursor = {case: 'beforeId', value: messageIds[0]};
		}
		return {deleted_count: deleted};
	}),

	route('DELETE', '/channels/:channel_id/messages/:message_id', async (request) => {
		const target = channelTarget(request);
		await mutate(
			request,
			'deleteMessages',
			DeleteMessagesRequestSchema,
			{channelId: target.channelId, messageIds: [snowflake(request.params.message_id)]},
			DeleteMessagesResponseSchema,
		);
		return undefined;
	}),

	// --- Реакции (Р75) ---
	// Ответ — 204: реакцию уже применил сам Fluxer, событие шлюза о ней он сведёт со своей.

	route('PUT', '/channels/:channel_id/messages/:message_id/reactions/:emoji/@me', async (request) => {
		const target = messageTarget(request);
		await mutate(
			request,
			'addReaction',
			AddReactionRequestSchema,
			{...where(target), emoji: reactionEmojiParam(request)},
			AddReactionResponseSchema,
		).catch((error: unknown) => {
			throw reactionError(request, target, error);
		});
		return undefined;
	}),
	route('DELETE', '/channels/:channel_id/messages/:message_id/reactions/:emoji/@me', (request) =>
		removeReaction(request, 0n),
	),
	/** Чужую — с правом управлять сообщениями в сообществе; ядро проверит его само (Р294). */
	route('DELETE', '/channels/:channel_id/messages/:message_id/reactions/:emoji/:user_id', (request) =>
		removeReaction(request, snowflake(request.params.user_id)),
	),
	route('DELETE', '/channels/:channel_id/messages/:message_id/reactions/:emoji', (request) =>
		clearReactions(request, reactionEmojiParam(request)),
	),
	route('DELETE', '/channels/:channel_id/messages/:message_id/reactions', (request) => clearReactions(request, '')),
	/** Кто поставил (Р294): по возрастанию id страницами, курсор — id последнего полученного. */
	route('GET', '/channels/:channel_id/messages/:message_id/reactions/:emoji/users', async (request) => {
		const target = messageTarget(request);
		const after = request.query.get('after');
		const limit = Number(request.query.get('limit') ?? 0);
		const response = await request.api.message.getReactionUsers(
			{
				...where(target),
				emoji: reactionEmojiParam(request),
				afterUserId: after ? snowflake(after) : 0n,
				limit: Number.isInteger(limit) && limit > 0 ? Math.min(limit, REACTION_USERS_MAX) : 0,
			},
			{signal: request.signal},
		);
		const items = response.users.map(userPartial);
		return {
			items,
			has_more: response.hasMore,
			next_after: response.hasMore ? (items.at(-1)?.id ?? null) : null,
		};
	}),

	// --- Закрепы (Р75) ---

	/**
	 * Ядро отдаёт все закреплённые разом (до 50, сначала закреплённые последними), Fluxer просит
	 * страницами: `before` — время закрепа последнего полученного.
	 */
	route('GET', '/channels/:channel_id/messages/pins', async (request) => {
		const target = channelTarget(request);
		const response = await request.api.message.getPinnedMessages(
			{channelId: target.channelId},
			{signal: request.signal},
		);
		const before = Date.parse(request.query.get('before') ?? '');
		const limit = Number(request.query.get('limit') ?? PINS_PAGE);
		const older = Number.isNaN(before)
			? response.messages
			: response.messages.filter((message) => Number(message.pinnedAtMs) < before);
		const page = older.slice(0, Number.isFinite(limit) && limit > 0 ? limit : PINS_PAGE);
		await ticketsFor(request, page);
		const context = target.gateway.translateContext();
		return {
			items: page.map((message) => ({
				message: wireMessage(message, response, context),
				pinned_at: isoFromMs(message.pinnedAtMs),
			})),
			has_more: older.length > page.length,
		};
	}),
	route('PUT', '/channels/:channel_id/pins/:message_id', async (request) => {
		const target = messageTarget(request);
		await mutate(request, 'pinMessage', PinMessageRequestSchema, where(target), PinMessageResponseSchema).catch(
			(error: unknown) => {
				throw pinError(request, target, error);
			},
		);
		return undefined;
	}),
	route('DELETE', '/channels/:channel_id/pins/:message_id', async (request) => {
		const target = messageTarget(request);
		await mutate(request, 'unpinMessage', UnpinMessageRequestSchema, where(target), UnpinMessageResponseSchema).catch(
			(error: unknown) => {
				throw pinError(request, target, error);
			},
		);
		return undefined;
	}),
	/**
	 * «Закрепы просмотрены» Fluxer отмечает у себя сам; у ядра такой отметки нет — она живёт до
	 * перезагрузки (на других устройствах точки «новый закреп» нет вовсе: в Synced её не приходит).
	 */
	route('POST', '/channels/:channel_id/pins/ack', async () => undefined),
];
