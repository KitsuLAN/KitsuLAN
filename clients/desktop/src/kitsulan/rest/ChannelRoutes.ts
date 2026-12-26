// SPDX-License-Identifier: AGPL-3.0-or-later
// Каналы сообщества: создание, изменение, права, перестановка, удаление, медленный режим — REST Fluxer
// → GuildService (шаг 5.2в, часть 3).

import Permission from '@app/features/permissions/state/Permission';
import {corePermissions} from '@app/kitsulan/gateway/translate/Common';
import {directGroup, guildChannel} from '@app/kitsulan/gateway/translate/Guild';
import {currentVoiceNodes} from '@app/kitsulan/instance/InstanceVoice';
import {deleteThread, updateThread} from '@app/kitsulan/rest/ThreadRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {
	type BridgeGateway,
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import type {MessageInitShape} from '@bufbuild/protobuf';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {ChannelOverwriteTypes, ChannelTypes, Permissions} from '@fluxer/constants/src/ChannelConstants';
import {ChannelFlags, settableChannelFlags} from '@fluxer/constants/src/ThreadConstants';
import {ContentWarningLevel} from '@fluxer/constants/src/GuildConstants';
import {
	type Channel,
	type ForumSettingsSchema,
	ChannelKind,
	OverwriteTarget,
	type PermissionOverwrite,
	type PermissionOverwriteSchema,
} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';

type Body = Readonly<Record<string, unknown>>;
type OverwriteInit = MessageInitShape<typeof PermissionOverwriteSchema>;

const bodyOf = (request: BridgeRequest): Body => (request.body ?? {}) as Body;

const KINDS: Readonly<Record<number, ChannelKind>> = {
	[ChannelTypes.GUILD_TEXT]: ChannelKind.TEXT,
	[ChannelTypes.GUILD_BROADCAST]: ChannelKind.BROADCAST,
	[ChannelTypes.GUILD_STAGE_VOICE]: ChannelKind.STAGE,
	[ChannelTypes.GUILD_VOICE]: ChannelKind.VOICE,
	[ChannelTypes.GUILD_CATEGORY]: ChannelKind.CATEGORY,
	[ChannelTypes.GUILD_RELEASES]: ChannelKind.RELEASES,
	// Новости Fluxer — новостной канал ядра (Р359).
	[ChannelTypes.GUILD_ANNOUNCEMENT]: ChannelKind.NEWS,
	[ChannelTypes.GUILD_FORUM]: ChannelKind.FORUM,
	[ChannelTypes.GUILD_MEDIA]: ChannelKind.MEDIA,
	[ChannelTypes.GUILD_LINK]: ChannelKind.LINK,
};

/** Смена вида (Р359): только текстовый ↔ новостной; тот же вид — ничего. */
function kindOf(request: BridgeRequest, current: ChannelKind, value: unknown): {kind?: ChannelKind} {
	if (value === undefined || value === null) return {};
	const kind = KINDS[value as number];
	if (kind === undefined) throw invalidField(request, 'type');
	return kind === current ? {} : {kind};
}

export const notSupported = (request: BridgeRequest, what: string) =>
	fluxerError(request.method, request.path, 501, APIErrorCodes.NOT_IMPLEMENTED, `У KitsuLAN этого нет: ${what}`);

export const invalidField = (request: BridgeRequest, field: string, message = 'Неверное значение') =>
	fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, message, [{path: field, message}]);

/** Канал сообщества, известный сессии, и его гильдия. */
export function knownChannel(
	request: BridgeRequest,
	gateway: BridgeGateway,
	channelId: bigint,
): {channel: Channel; parent: Channel | undefined} {
	const context = gateway.translateContext();
	const channel = context.channel(channelId);
	if (channel === undefined) {
		throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_CHANNEL, 'Канал не найден');
	}
	return {channel, parent: channel.parentId !== 0n ? context.channel(channel.parentId) : undefined};
}

/** Переопределения Fluxer (`{id, type, allow, deny}`, маски строкой) → переопределения ядра. */
export function overwritesOf(request: BridgeRequest, value: unknown): Array<OverwriteInit> {
	if (value === null || value === undefined) return [];
	if (!Array.isArray(value)) throw invalidField(request, 'permission_overwrites');
	return (value as Array<Record<string, unknown> | null>).map((item) => {
		if (item === null || typeof item.id !== 'string') throw invalidField(request, 'permission_overwrites');
		return {
			target: item.type === ChannelOverwriteTypes.MEMBER ? OverwriteTarget.MEMBER : OverwriteTarget.ROLE,
			targetId: snowflake(item.id),
			allow: corePermissions(item.allow),
			deny: corePermissions(item.deny),
		};
	});
}

const overwriteKey = (o: OverwriteInit | PermissionOverwrite): string =>
	`${o.target}:${o.targetId}:${o.allow ?? 0n}:${o.deny ?? 0n}`;

const sameOverwrites = (a: ReadonlyArray<OverwriteInit>, b: ReadonlyArray<PermissionOverwrite>): boolean => {
	const left = a.filter((o) => (o.allow ?? 0n) !== 0n || (o.deny ?? 0n) !== 0n).map(overwriteKey);
	const right = b.map(overwriteKey);
	return left.length === right.length && left.every((key) => right.includes(key));
};

/**
 * Свои переопределения канала. У Fluxer наследования нет: канал без своих он видит с правами
 * категории. Прислал те же, что у категории, — канал наследует её (Р34), ядру — пустой список.
 */
function ownOverwrites(desired: Array<OverwriteInit>, parent: Channel | undefined): Array<OverwriteInit> {
	return parent !== undefined && parent.overwrites.length > 0 && sameOverwrites(desired, parent.overwrites)
		? []
		: desired;
}

/** Секунды Fluxer → миллисекунды ядра. */
function slowmodeMs(request: BridgeRequest, value: unknown): number {
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
		throw invalidField(request, 'rate_limit_per_user');
	}
	return value * 1000;
}

/** NSFW у ядра — флаг канала, без наследования (Р41): «наследовать» Fluxer — не NSFW. */
function nsfwOf(request: BridgeRequest, kind: ChannelKind, value: unknown): boolean | undefined {
	if (value !== null && typeof value !== 'boolean') throw invalidField(request, 'nsfw_override');
	if (kind === ChannelKind.CATEGORY) {
		if (value === true) throw notSupported(request, 'NSFW у категории');
		return undefined;
	}
	return value === true;
}

/** Текст предупреждения: `null` — обычный текст клиента (пусто у ядра). */
export function contentWarningText(request: BridgeRequest, value: unknown): string {
	if (value === null) return '';
	if (typeof value !== 'string') throw invalidField(request, 'content_warning_text');
	return value;
}

/** Своё предупреждение канала (паритет 2.3, Р364): «наследовать» Fluxer — выключено; у категории его нет. */
function contentWarningOf(
	request: BridgeRequest,
	kind: ChannelKind,
	body: Body,
): {contentWarning?: boolean; contentWarningText?: string} {
	const level = body.content_warning_level;
	if (level !== undefined && level !== ContentWarningLevel.INHERIT && level !== ContentWarningLevel.CONTENT_WARNING) {
		throw invalidField(request, 'content_warning_level');
	}
	if (kind === ChannelKind.CATEGORY) {
		if (level === ContentWarningLevel.CONTENT_WARNING) throw notSupported(request, 'предупреждение у категории');
		return {};
	}
	return {
		...(level !== undefined && {contentWarning: level === ContentWarningLevel.CONTENT_WARNING}),
		...('content_warning_text' in body && {contentWarningText: contentWarningText(request, body.content_warning_text)}),
	};
}

const FORUM_FIELDS = [
	'flags',
	'default_reaction_emoji',
	'default_sort_order',
	'default_forum_layout',
	'default_tag_setting',
	'available_tags',
];

type ForumInit = MessageInitShape<typeof ForumSettingsSchema>;

function forumId(request: BridgeRequest, raw: unknown): bigint {
	const value = snowflake(raw);
	if (value <= 0n || value > 0x7fffffffffffffffn) throw invalidField(request, 'id');
	return value;
}

function forumEmoji(request: BridgeRequest, raw: unknown) {
	if (raw == null) return {};
	if (typeof raw !== 'object') throw invalidField(request, 'emoji');
	const value = raw as Body;
	if (value.emoji_name != null && typeof value.emoji_name !== 'string') throw invalidField(request, 'emoji_name');
	return {
		emojiName: value.emoji_name ?? '',
		emojiId: value.emoji_id == null ? 0n : forumId(request, value.emoji_id),
	};
}

function forumTag(request: BridgeRequest, raw: unknown) {
	const tag = raw as Body;
	if (!tag || typeof tag.name !== 'string') throw invalidField(request, 'name');
	return {
		id: tag.id == null ? 0n : forumId(request, tag.id),
		name: tag.name,
		moderated: tag.moderated === true,
		emoji: forumEmoji(request, tag),
	};
}

function forumOf(request: BridgeRequest, kind: ChannelKind, body: Body): {forum?: ForumInit} {
	if (!FORUM_FIELDS.some((key) => key in body)) return {};
	if (kind !== ChannelKind.FORUM && kind !== ChannelKind.MEDIA) throw invalidField(request, 'forum');
	const forum: ForumInit = {};
	if ('flags' in body) {
		const flags = body.flags;
		const type = kind === ChannelKind.MEDIA ? ChannelTypes.GUILD_MEDIA : ChannelTypes.GUILD_FORUM;
		if (typeof flags !== 'number' || (flags & settableChannelFlags(type)) !== flags) throw invalidField(request, 'flags');
		forum.requireTag = Boolean(flags & ChannelFlags.REQUIRE_TAG);
		forum.hideDownloads = Boolean(flags & ChannelFlags.HIDE_MEDIA_DOWNLOAD_OPTIONS);
	}
	if ('default_tag_setting' in body) {
		const value = body.default_tag_setting;
		if (value != null && value !== 'match_all' && value !== 'match_some') throw invalidField(request, 'default_tag_setting');
		forum.matchAll = value === 'match_all';
	}
	if ('default_sort_order' in body) {
		const value = body.default_sort_order ?? 0;
		if (value !== 0 && value !== 1) throw invalidField(request, 'default_sort_order');
		forum.sort = value;
	}
	if ('default_forum_layout' in body) {
		const value = body.default_forum_layout;
		if (value !== 0 && value !== 1 && value !== 2) throw invalidField(request, 'default_forum_layout');
		forum.layout = value;
	}
	if ('default_reaction_emoji' in body) forum.defaultReaction = forumEmoji(request, body.default_reaction_emoji);
	if ('available_tags' in body) {
		if (!Array.isArray(body.available_tags)) throw invalidField(request, 'available_tags');
		const tags = body.available_tags.map((tag) => forumTag(request, tag));
		forum.tagChange = {case: 'availableTags', value: {tags}};
	}
	return {forum};
}

async function editForumTag(request: BridgeRequest, action: 'addTag' | 'updateTag' | 'deleteTag') {
	const channelId = snowflake(request.params.channel_id);
	const {channel, parent} = knownChannel(request, requireGateway(request), channelId);
	const tagId = action === 'addTag' ? 0n : forumId(request, request.params.tag_id);
	const tagChange: ForumInit['tagChange'] = action === 'deleteTag'
		? {case: 'deleteTag', value: tagId}
		: {case: action, value: {...forumTag(request, bodyOf(request)), id: tagId}};
	const response = await request.api.guild.updateChannel(
		{guildId: channel.guildId, channelId, forum: {tagChange}},
		{signal: request.signal},
	);
	if (!response.channel) throw invalidField(request, 'channel_id');
	return guildChannel(response.channel, parent, undefined);
}

function linkOf(request: BridgeRequest, kind: ChannelKind, body: Body): {url?: string} {
	if (!('url' in body)) return {};
	if (kind !== ChannelKind.LINK && (body.url == null || body.url === '')) return {};
	if (kind !== ChannelKind.LINK || typeof body.url !== 'string') throw invalidField(request, 'url');
	return {url: body.url.trim()};
}

const CREATE_FIELDS = new Set([
	'kitsulan_feedback',
	'url',
	...FORUM_FIELDS,
	'rate_limit_per_user',
	'default_auto_archive_duration',
	'default_thread_rate_limit_per_user',
	'name',
	'type',
	'parent_id',
	'permission_overwrites',
	'topic',
	'nsfw',
	'position',
	'bitrate',
	'user_limit',
	// Предел подключений одного человека (Р369).
	'voice_connection_limit',
]);
const UPDATE_FIELDS = new Set([
	'url',
	...FORUM_FIELDS,
	'name',
	'topic',
	'rate_limit_per_user',
	'nsfw_override',
	'permission_overwrites',
	'bitrate',
	'user_limit',
	'voice_connection_limit',
	// Сквозное шифрование звонков голосового канала (Ш7д, Р326): поле формы KitsuLAN.
	'kitsulan_e2ee',
	// Регион голосового канала — узел звонков (Р341).
	'rtc_region',
	// Текстовый ↔ новостной (Р359).
	'type',
	// Умолчания новых веток (Р360).
	'default_auto_archive_duration',
	'default_thread_rate_limit_per_user',
	// Своё предупреждение о содержимом (Р364).
	'content_warning_level',
	'content_warning_text',
]);

/** Умолчания новых веток (Р360): срок в минутах (null — 3 дня) и медленный режим в секундах. */
function threadDefaultsOf(
	request: BridgeRequest,
	body: Body,
): {defaultAutoArchiveMinutes?: number; defaultThreadSlowmodeMs?: number} {
	const result: {defaultAutoArchiveMinutes?: number; defaultThreadSlowmodeMs?: number} = {};
	if ('default_auto_archive_duration' in body) {
		const minutes = body.default_auto_archive_duration ?? 0;
		if (typeof minutes !== 'number' || !Number.isInteger(minutes)) {
			throw invalidField(request, 'default_auto_archive_duration');
		}
		result.defaultAutoArchiveMinutes = minutes;
	}
	if ('default_thread_rate_limit_per_user' in body) {
		result.defaultThreadSlowmodeMs = slowmodeMs(request, body.default_thread_rate_limit_per_user);
	}
	return result;
}

/** Флаг шифрования звонков голосового канала (Ш7д): только у голосового и только смена. */
function e2eeOf(request: BridgeRequest, kind: ChannelKind, body: Body, current: boolean): {e2ee?: boolean} {
	const value = body.kitsulan_e2ee;
	if (value === undefined || value === null) return {};
	if (typeof value !== 'boolean') throw invalidField(request, 'kitsulan_e2ee');
	if (kind !== ChannelKind.VOICE) throw notSupported(request, 'шифрование звонков не голосового канала');
	return value === current ? {} : {e2ee: value};
}

/**
 * Регион голосового канала — узел звонков (Р341): id узла строкой, `null` — «Автоматически»; только у
 * голосового и только смена.
 */
function voiceNodeOf(request: BridgeRequest, kind: ChannelKind, body: Body, current: bigint): {voiceNode?: bigint} {
	if (!('rtc_region' in body)) return {};
	const value = body.rtc_region;
	if (value !== null && typeof value !== 'string') throw invalidField(request, 'rtc_region');
	const voiceNode = value === null || value === '' ? 0n : snowflake(value);
	if (voiceNode === current) return {};
	if (kind !== ChannelKind.VOICE && kind !== ChannelKind.STAGE && kind !== ChannelKind.BROADCAST) throw notSupported(request, 'регион не голосового канала');
	return {voiceNode};
}

/**
 * Регионы голосового канала для Fluxer (`/channels/:id/rtc-regions`, Р341): голосовые узлы инстанса;
 * узлы «только зашифрованные звонки» — только каналу с шифрованием, иначе ядро их не примет.
 */
function rtcRegionsOf(channel: Channel): Array<{id: string; name: string; emoji: string}> {
	return currentVoiceNodes()
		.filter((node) => channel.e2ee || !node.e2eeOnly)
		.map((node) => ({id: id(node.nodeId), name: node.name, emoji: node.emoji}));
}

/**
 * Битрейт и пределы голосового канала из тела Fluxer: участников (Р261) и подключений одного человека
 * (Р369). Fluxer шлёт их с каждым сохранением; у других каналов и без изменений — ничего.
 */
function voiceLimitsOf(
	request: BridgeRequest,
	kind: ChannelKind,
	body: Body,
	current?: {bitrate: number; userLimit: number; voiceConnectionLimit: number},
): {bitrate?: number; userLimit?: number; voiceConnectionLimit?: number} {
	if (kind !== ChannelKind.VOICE && kind !== ChannelKind.STAGE && kind !== ChannelKind.BROADCAST) return {};
	const number = (field: string): number | undefined => {
		const value = body[field];
		if (value === undefined || value === null) return undefined;
		if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) throw invalidField(request, field);
		return value;
	};
	const bitrate = number('bitrate');
	const userLimit = number('user_limit');
	const voiceConnectionLimit = kind === ChannelKind.STAGE || kind === ChannelKind.BROADCAST ? undefined : number('voice_connection_limit');
	return {
		...(bitrate !== undefined && bitrate !== current?.bitrate && {bitrate}),
		...(userLimit !== undefined && userLimit !== current?.userLimit && {userLimit}),
		...(voiceConnectionLimit !== undefined &&
			voiceConnectionLimit !== current?.voiceConnectionLimit && {voiceConnectionLimit}),
	};
}

/**
 * Поле, которого у ядра нет, — отказ; пустое значение (Fluxer шлёт `url: ''` из формы, пустые
 * списки фильтров) — «не задано». `ignored` — поля, которые ядро молча пропускает.
 */
export function rejectUnknown(
	request: BridgeRequest,
	body: Body,
	known: ReadonlySet<string>,
	ignored: ReadonlySet<string> = new Set(),
): void {
	const unset = (value: unknown) =>
		value === null || value === undefined || value === '' || (Array.isArray(value) && value.length === 0);
	const unknown = Object.keys(body).filter((key) => !known.has(key) && !ignored.has(key) && !unset(body[key]));
	if (unknown.length > 0) throw notSupported(request, unknown.join(', '));
}

/** Перемещение Fluxer `{id, parent_id, preceding_sibling_id, lock_permissions}` → место у ядра. */
function placementOf(request: BridgeRequest, gateway: BridgeGateway, item: Record<string, unknown> | null) {
	if (item === null || typeof item.id !== 'string') throw invalidField(request, 'id');
	if (item.lock_permissions === true) throw notSupported(request, 'синхронизация прав при перемещении');
	const channelId = snowflake(item.id);
	const {channel} = knownChannel(request, gateway, channelId);
	const parentId = item.parent_id === undefined ? channel.parentId : snowflake(item.parent_id ?? '');
	let afterId: bigint;
	if (item.preceding_sibling_id !== undefined) {
		afterId = snowflake(item.preceding_sibling_id ?? '');
	} else {
		// Без соседа — по позиции среди видимых сессии каналов того же родителя.
		const position = typeof item.position === 'number' ? item.position : 0;
		const siblings = gatewaySiblings(gateway, channel.guildId, parentId, channelId);
		afterId = position > 0 ? (siblings[Math.min(position, siblings.length) - 1]?.channelId ?? 0n) : 0n;
	}
	return {channelId, parentId, afterId};
}

function gatewaySiblings(gateway: BridgeGateway, guildId: bigint, parentId: bigint, except: bigint): Array<Channel> {
	const context = gateway.translateContext();
	return context
		.children(parentId)
		.filter((channel) => channel.guildId === guildId && channel.channelId !== except)
		.sort((a, b) => a.position - b.position);
}

// A group icon travels with the private roster, never through the public profile CDN.
async function groupIcon(value: unknown): Promise<Uint8Array> {
	if (value === null) return new Uint8Array();
	if (typeof value !== 'string' || !value.startsWith('data:image/')) throw new Error('Invalid group icon');
	const image = new Image();
	image.src = value;
	await image.decode();
	const canvas = document.createElement('canvas');
	const ctx = canvas.getContext('2d');
	if (!ctx) throw new Error('Cannot resize group icon');
	for (const side of [128, 96, 64]) {
		canvas.width = canvas.height = side;
		ctx.drawImage(image, 0, 0, side, side);
		const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/webp', 0.8));
		if (blob?.type === 'image/webp' && blob.size <= 8192) return new Uint8Array(await blob.arrayBuffer());
	}
	throw new Error('Cannot encode group icon');
}

export const CHANNEL_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/channels/:channel_id/tags', (request) => editForumTag(request, 'addTag')),
	route('PUT', '/channels/:channel_id/tags/:tag_id', (request) => editForumTag(request, 'updateTag')),
	route('DELETE', '/channels/:channel_id/tags/:tag_id', (request) => editForumTag(request, 'deleteTag')),

	/** Канал сразу целиком — с правами: закрытый канал ни мгновения не бывает открытым. */
	route('POST', '/guilds/:guild_id/channels', async (request) => {
		const gateway = requireGateway(request);
		const body = bodyOf(request);
		rejectUnknown(request, body, CREATE_FIELDS);
		const kind = KINDS[body.type as number];
		if (kind === undefined) throw notSupported(request, 'такой вид канала');
		const parentId = snowflake(body.parent_id ?? '');
		const parent = parentId !== 0n ? gateway.translateContext().channel(parentId) : undefined;
		const feedback = body.kitsulan_feedback === true;
		if (feedback && kind !== ChannelKind.FORUM) throw invalidField(request, 'kitsulan_feedback');
		const settings = forumOf(request, kind, body);
		if (feedback) settings.forum = {...settings.forum, feedback: true};
		// Форум ошибок всегда хранит свои права, даже если они совпадают с категорией.
		const overwrites = overwritesOf(request, body.permission_overwrites);
		const response = await request.api.guild.createChannel(
			{
				guildId: snowflake(request.params.guild_id),
				kind,
				name: typeof body.name === 'string' ? body.name : '',
				parentId,
				topic: typeof body.topic === 'string' ? body.topic : '',
				nsfw: body.nsfw === true,
				...linkOf(request, kind, body),
				...settings,
				...threadDefaultsOf(request, body),
				...('rate_limit_per_user' in body && {slowmodeMs: slowmodeMs(request, body.rate_limit_per_user)}),
				...(typeof body.position === 'number' && {position: body.position}),
				...voiceLimitsOf(request, kind, body),
				overwrites: feedback ? overwrites : ownOverwrites(overwrites, parent),
			},
			{signal: request.signal},
		);
		if (response.channel === undefined) throw invalidField(request, 'name', 'Ядро не вернуло канал');
		return guildChannel(response.channel, parent, undefined);
	}),

	/** Изменение канала; права (`permission_overwrites`) — целиком, одной записью. */
	route('PATCH', '/channels/:channel_id', async (request) => {
		const gateway = requireGateway(request);
		const channelId = snowflake(request.params.channel_id);
		const context = gateway.translateContext();
		if (context.directGroup(channelId)) {
			const body = bodyOf(request);
			rejectUnknown(request, body, new Set(['owner_id', 'name', 'group_full_history', 'icon']));
			const {group} = await request.api.direct.changeDirectGroup({
				channelId,
				change: body.owner_id != null ? {case: 'transferOwner', value: snowflake(body.owner_id)} : {
					case: 'settings',
					value: {
						name: body.name === null ? '' : typeof body.name === 'string' ? body.name : undefined,
						...('icon' in body && {iconWebp: await groupIcon(body.icon)}),
						fullHistory: typeof body.group_full_history === 'boolean' ? body.group_full_history : undefined,
					},
				},
			}, {signal: request.signal});
			if (!group) throw new Error('Ядро не вернуло группу');
			return directGroup(group, context.selfId);
		}
		// Ветка (Р360) — своей командой.
		if (gateway.translateContext().thread(channelId) !== undefined) return updateThread(request, channelId);
		const {channel, parent} = knownChannel(request, gateway, channelId);
		const body = bodyOf(request);
		rejectUnknown(request, body, UPDATE_FIELDS);
		const guildId = channel.guildId;
		const changes = {
			...(typeof body.name === 'string' && {name: body.name}),
			...('topic' in body && {topic: typeof body.topic === 'string' ? body.topic : ''}),
			...('rate_limit_per_user' in body && {slowmodeMs: slowmodeMs(request, body.rate_limit_per_user)}),
			...voiceLimitsOf(request, channel.kind, body, channel),
			...e2eeOf(request, channel.kind, body, channel.e2ee),
			...voiceNodeOf(request, channel.kind, body, channel.voiceNode),
			...kindOf(request, channel.kind, body.type),
			...linkOf(request, channel.kind, body),
			...forumOf(request, channel.kind, body),
			...threadDefaultsOf(request, body),
			...contentWarningOf(request, channel.kind, body),
		};
		const nsfw = 'nsfw_override' in body ? nsfwOf(request, channel.kind, body.nsfw_override) : undefined;
		let updated = channel;
		if (Object.keys(changes).length > 0 || nsfw !== undefined) {
			const response = await request.api.guild.updateChannel(
				{guildId, channelId, ...changes, ...(nsfw !== undefined && {nsfw})},
				{signal: request.signal},
			);
			updated = response.channel ?? updated;
		}
		if ('permission_overwrites' in body) {
			const requested = overwritesOf(request, body.permission_overwrites);
			const desired = channel.forum?.feedback ? requested : ownOverwrites(requested, parent);
			const response = await request.api.guild.replacePermissionOverwrites(
				{guildId, channelId, overwrites: desired},
				{signal: request.signal},
			);
			updated = response.channel ?? updated;
		}
		return guildChannel(updated, parent, undefined);
	}),

	/** Регионы голосового канала — голосовые узлы инстанса (Р341). */
	route('GET', '/channels/:channel_id/rtc-regions', async (request) => {
		const gateway = requireGateway(request);
		const {channel} = knownChannel(request, gateway, snowflake(request.params.channel_id));
		return rtcRegionsOf(channel);
	}),

	route('DELETE', '/channels/:channel_id', async (request) => {
		const gateway = requireGateway(request);
		const channelId = snowflake(request.params.channel_id);
		if (gateway.translateContext().directGroup(channelId)) {
			await request.api.direct.changeDirectGroup({channelId, change: {case: 'leave', value: true}}, {signal: request.signal});
			return undefined;
		}
		if (gateway.guildOf(channelId) === 0n) {
			await request.api.direct.closeDirectChannel({channelId}, {signal: request.signal});
			return undefined;
		}
		// Ветка (Р360) — своей командой.
		const thread = gateway.translateContext().thread(channelId);
		if (thread !== undefined) return deleteThread(request, channelId, thread);
		const {channel, parent} = knownChannel(request, gateway, channelId);
		await request.api.guild.deleteChannel({guildId: channel.guildId, channelId}, {signal: request.signal});
		return guildChannel(channel, parent, undefined);
	}),

	/**
	 * Перестановка одной записью (`ReorderChannels`). Fluxer называет соседа, после которого встать, —
	 * среди каналов, которые видит. Скрытые («скрывать NSFW») и невидимые каналы ядро оставляет на их
	 * местах между собой.
	 */
	route('PATCH', '/guilds/:guild_id/channels', async (request) => {
		const gateway = requireGateway(request);
		const body = request.body;
		if (!Array.isArray(body)) throw invalidField(request, 'channels');
		const placements = (body as Array<Record<string, unknown> | null>).map((item) =>
			placementOf(request, gateway, item),
		);
		await request.api.guild.reorderChannels(
			{guildId: snowflake(request.params.guild_id), placements},
			{signal: request.signal},
		);
		return undefined;
	}),

	/**
	 * Медленный режим канала — из памяти сессии: срок у канала, обход — по правам Fluxer. Сколько ждать
	 * до следующего сообщения, ядро скажет ошибкой при отправке (`RATE_LIMITED` канала).
	 */
	route('GET', '/channels/:channel_id/slowmode', async (request) => {
		const gateway = requireGateway(request);
		const channelId = snowflake(request.params.channel_id);
		const {channel} = knownChannel(request, gateway, channelId);
		const context = {channelId: request.params.channel_id, guildId: channel.guildId.toString()};
		return {
			rate_limit_per_user: Math.ceil(channel.slowmodeMs / 1000),
			retry_after_ms: 0,
			can_bypass:
				Permission.can(Permissions.MANAGE_MESSAGES, context) || Permission.can(Permissions.MANAGE_CHANNELS, context),
		};
	}),
];
