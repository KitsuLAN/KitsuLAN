// SPDX-License-Identifier: AGPL-3.0-or-later
// Поиск по сообщениям (Р309): `POST /search/messages` Fluxer → `MessageService.SearchMessages`.
// Ищет ядро — в Postgres; мост переводит область, фильтры и ответ.

import {wireMessage} from '@app/kitsulan/gateway/translate/Message';
import {ticketsFor} from '@app/kitsulan/rest/AttachmentRoutes';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {
	EmbedKind,
	SearchHas,
	type SearchMessagesRequest,
	SearchScope,
	SearchSort,
} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

type Body = Record<string, unknown>;

/** Страница Fluxer — до 25 (`hits_per_page`), номер — с 1. */
const PAGE_MAX = 25;

/**
 * `has:` Fluxer. Опросов и пересланных у KitsuLAN нет: `has:poll` не находит ничего, исключать их
 * нечего.
 */
const HAS: Readonly<Record<string, SearchHas | null>> = {
	file: SearchHas.FILE,
	image: SearchHas.IMAGE,
	video: SearchHas.VIDEO,
	sound: SearchHas.SOUND,
	sticker: SearchHas.STICKER,
	embed: SearchHas.EMBED,
	link: SearchHas.LINK,
	poll: null,
	snapshot: null,
};

/** `embed-type:` Fluxer. Превью видео и звука ядро не строит: таких не найдётся. */
const EMBED_TYPES: Readonly<Record<string, EmbedKind | null>> = {
	image: EmbedKind.IMAGE,
	article: EmbedKind.ARTICLE,
	video: null,
	sound: null,
};

/** Ответ «ничего»: фильтр, которому у KitsuLAN ничто не отвечает. */
class NothingMatches extends Error {}

function strings(request: BridgeRequest, body: Body, key: string): Array<string> {
	const value = body[key];
	if (value === undefined || value === null) return [];
	if (!Array.isArray(value) || value.some((item) => typeof item !== 'string')) throw invalidField(request, key);
	return value as Array<string>;
}

function snowflakes(request: BridgeRequest, body: Body, key: string): Array<bigint> {
	return strings(request, body, key).map((value) => snowflake(value));
}

/** Включённые значения: все известны ядру или ничего не найти; `allOf` — нужно ли каждое. */
function mapped<T>(values: Array<string>, table: Readonly<Record<string, T | null>>, allOf: boolean): Array<T> {
	const known = values.flatMap((value) => {
		const kind = table[value];
		return kind === undefined || kind === null ? [] : [kind];
	});
	if (values.length > 0 && (allOf ? known.length < values.length : known.length === 0)) throw new NothingMatches();
	return known;
}

/** Исключённые: неизвестное ядру и так ни у кого не встретится. */
function excluded<T>(values: Array<string>, table: Readonly<Record<string, T | null>>): Array<T> {
	return values.flatMap((value) => {
		const kind = table[value];
		return kind === undefined || kind === null ? [] : [kind];
	});
}

type Scope = Pick<SearchMessagesRequest, 'scope' | 'guildId' | 'channelIds'>;

/**
 * Область Fluxer: `current` — сообщество (`context_guild_id`) или личный канал
 * (`context_channel_id`); закрытых личных каналов у KitsuLAN нет — `open_dms` то же, что `all_dms`.
 * `channel_ids` (`in:`) сужают область.
 */
function scopeOf(request: BridgeRequest, body: Body): Scope {
	const channelIds = snowflakes(request, body, body.channel_ids !== undefined ? 'channel_ids' : 'channel_id');
	switch (body.scope ?? 'current') {
		case 'all_dms':
		case 'open_dms':
			return {scope: SearchScope.DIRECT, guildId: 0n, channelIds};
		case 'all_guilds':
			return {scope: SearchScope.GUILDS, guildId: 0n, channelIds};
		case 'all':
		case 'open_dms_and_all_guilds':
			return {scope: SearchScope.ALL, guildId: 0n, channelIds};
		case 'current':
			if (body.context_guild_id) {
				return {scope: SearchScope.GUILD, guildId: snowflake(body.context_guild_id), channelIds};
			}
			if (body.context_channel_id) {
				return {scope: SearchScope.UNSPECIFIED, guildId: 0n, channelIds: [snowflake(body.context_channel_id)]};
			}
			throw invalidField(request, 'context_channel_id', 'Нужен канал или сообщество');
		default:
			throw invalidField(request, 'scope');
	}
}

/**
 * Автор у KitsuLAN всегда человек: `author-type:bot` или `webhook` без `user` не находит ничего,
 * исключённый `user` — тоже.
 */
function checkAuthorTypes(request: BridgeRequest, body: Body): void {
	const include = strings(request, body, 'author_type');
	if (include.length > 0 && !include.includes('user')) throw new NothingMatches();
	if (strings(request, body, 'exclude_author_type').includes('user')) throw new NothingMatches();
}

function searchRequest(request: BridgeRequest, body: Body, page: number, limit: number) {
	checkAuthorTypes(request, body);
	const content = typeof body.content === 'string' ? [body.content] : [];
	return {
		...scopeOf(request, body),
		excludeChannelIds: snowflakes(request, body, 'exclude_channel_id'),
		// `content` и `any:` (`contents`) у Fluxer — все слова сразу, как у ядра.
		text: [...content, ...strings(request, body, 'contents')].join(' '),
		phrases: strings(request, body, 'exact_phrases'),
		authorIds: snowflakes(request, body, 'author_id'),
		excludeAuthorIds: snowflakes(request, body, 'exclude_author_id'),
		mentionUserIds: snowflakes(request, body, 'mentions'),
		excludeMentionUserIds: snowflakes(request, body, 'exclude_mentions'),
		mentionEveryone: body.mention_everyone === true,
		pinned: typeof body.pinned === 'boolean' ? body.pinned : undefined,
		has: mapped(strings(request, body, 'has'), HAS, true),
		excludeHas: excluded(strings(request, body, 'exclude_has'), HAS),
		embedKinds: mapped(strings(request, body, 'embed_type'), EMBED_TYPES, false),
		excludeEmbedKinds: excluded(strings(request, body, 'exclude_embed_type'), EMBED_TYPES),
		embedSites: strings(request, body, 'embed_provider'),
		excludeEmbedSites: strings(request, body, 'exclude_embed_provider'),
		linkHosts: strings(request, body, 'link_hostname'),
		excludeLinkHosts: strings(request, body, 'exclude_link_hostname'),
		filenames: strings(request, body, 'attachment_filename'),
		excludeFilenames: strings(request, body, 'exclude_attachment_filename'),
		extensions: strings(request, body, 'attachment_extension'),
		excludeExtensions: strings(request, body, 'exclude_attachment_extension'),
		minId: body.min_id ? snowflake(body.min_id) : 0n,
		maxId: body.max_id ? snowflake(body.max_id) : 0n,
		sort: body.sort_by === 'relevance' ? SearchSort.RELEVANCE : SearchSort.UNSPECIFIED,
		ascending: body.sort_order === 'asc',
		includeNsfw: body.include_nsfw === true,
		page,
		limit,
	};
}

function pageNumber(value: unknown, fallback: number, max: number): number {
	const number = Number(value ?? fallback);
	return Number.isInteger(number) && number >= 1 ? Math.min(number, max) : fallback;
}

export const SEARCH_ROUTES: ReadonlyArray<Route> = [
	/**
	 * Сообщения — в порядке ядра (по времени или по совпадению); участники — по сообществу канала
	 * сообщения: переводчик узнаёт их по одному `user_id`. Каналы ответа Fluxer — пусто: сессия
	 * знает все каналы, где можно искать.
	 */
	route('POST', '/search/messages', async (request) => {
		const context = requireGateway(request).translateContext();
		const body = (request.body ?? {}) as Body;
		const limit = pageNumber(body.hits_per_page, PAGE_MAX, PAGE_MAX);
		const page = pageNumber(body.page, 1, Number.MAX_SAFE_INTEGER);
		const empty = {messages: [], channels: [], total: 0, hits_per_page: limit, page};
		let fields: ReturnType<typeof searchRequest>;
		try {
			fields = searchRequest(request, body, page, limit);
		} catch (error) {
			if (error instanceof NothingMatches) return empty;
			throw error;
		}
		const response = await request.api.message.searchMessages(fields, {signal: request.signal});
		await ticketsFor(request, response.messages);
		const byGuild = new Map<bigint, {users: typeof response.users; members: typeof response.members}>();
		const partiesOf = (guildId: bigint) => {
			let parties = byGuild.get(guildId);
			if (parties === undefined) {
				const members = response.members.filter((member) => member.guildId === guildId);
				parties = {users: response.users, members};
				byGuild.set(guildId, parties);
			}
			return parties;
		};
		return {
			messages: response.messages.map((message) => wireMessage(message, partiesOf(message.guildId), context)),
			channels: [],
			total: response.total,
			hits_per_page: limit,
			page,
		};
	}),
];
