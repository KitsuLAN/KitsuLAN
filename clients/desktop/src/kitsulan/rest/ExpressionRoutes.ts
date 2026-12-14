// SPDX-License-Identifier: AGPL-3.0-or-later
// Свои эмодзи и стикеры сообщества (Р292) — вкладки «Эмодзи» и «Стикеры» настроек сообщества: список,
// добавление (эмодзи — пачкой), правка, удаление. Картинку мост грузит в Kitsunebi по паспорту ядра (`GUILD_EMOJI`, право
// `manage_expressions` — отказ до загрузки), команде ядра отдаёт BLAKE3; анимацию ядро узнаёт у
// Kitsunebi. Fluxer шлёт картинку base64 без префикса (обычная — уже PNG 128×128) или data URL (SVG).
// Стикер — так же, паспорт `GUILD_STICKER`. Сами картинки Fluxer берёт по id — `/emojis/{id}` и
// `/stickers/{id}` ядра, без моста.

import {ProfileImageUploadFailed, uploadProfileImage} from '@app/kitsulan/files/ProfileImageUpload';
import {guildEmoji, guildProperties, guildSticker} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {dataUrlBlob} from '@app/kitsulan/rest/ImageFields';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import type {GuildEmojiWithUser, GuildStickerWithUser} from '@fluxer/schema/src/domains/guild/GuildEmojiSchemas';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {GuildEmoji, GuildSticker} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';

type Body = Readonly<Record<string, unknown>>;

const bodyOf = (request: BridgeRequest): Body => (request.body ?? {}) as Body;
const guildIdOf = (request: BridgeRequest): bigint => snowflake(request.params.guild_id);

/** Картинка эмодзи от Fluxer: data URL или base64 без префикса; не разобрать — `null`. */
function emojiBlob(value: unknown): Blob | null {
	if (typeof value !== 'string' || value === '') return null;
	if (value.startsWith('data:')) return dataUrlBlob(value);
	try {
		return new Blob([Uint8Array.from(atob(value), (char) => char.charCodeAt(0))]);
	} catch {
		return null;
	}
}

const withUser = (emoji: GuildEmoji, user: UserPartial): GuildEmojiWithUser => ({...guildEmoji(emoji), user});
const stickerWithUser = (sticker: GuildSticker, user: UserPartial): GuildStickerWithUser => ({
	...guildSticker(sticker),
	user,
});

/** Свой пользователь — тот, кто только что добавил эмодзи или стикер. */
function selfCard(request: BridgeRequest): UserPartial {
	const context = request.gateway?.translateContext();
	const self = context?.user(context.selfId);
	return self !== undefined ? userCard(self) : unknownUser(context?.selfId ?? 0n);
}

/** Теги стикера Fluxer: список строк; не список — ошибка у поля. */
function tagsOf(request: BridgeRequest, value: unknown): Array<string> {
	if (!Array.isArray(value) || value.some((tag) => typeof tag !== 'string')) throw invalidField(request, 'tags');
	return value as Array<string>;
}

/** Отказ ядра у одного эмодзи — строкой для списка «не добавлены» Fluxer. */
const reason = (error: unknown): string => {
	const violation = kitsulanError(error)?.fieldViolations[0];
	return violation ? fieldText(violation) : connectErrorText(error);
};

function expressionOf(request: BridgeRequest) {
	const {emoji_id, sticker_id} = request.params;
	return emoji_id !== undefined
		? {case: 'emojiId' as const, value: snowflake(emoji_id)}
		: {case: 'stickerId' as const, value: snowflake(sticker_id)};
}

async function metadata(request: BridgeRequest) {
	const item = await request.api.guild.getExpressionMetadata(
		{expression: expressionOf(request)},
		{signal: request.signal},
	);
	return {
		id: id(item.id),
		guild_id: id(item.guildId),
		name: item.name,
		animated: item.animated,
		allow_cloning: item.allowCloning,
	};
}

async function source(request: BridgeRequest) {
	try {
		const {guild} = await request.api.guild.getExpressionSource(
			{expression: expressionOf(request)},
			{signal: request.signal},
		);
		if (guild) {
			const {id, name, icon, features} = guildProperties(guild);
			return {id, name, icon, features};
		}
	} catch (error) {
		if (!(error instanceof ConnectError) || error.code !== Code.NotFound) throw error;
	}
	throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_GUILD, 'Сообщество не найдено');
}

function cloneError(request: BridgeRequest, error: unknown, kind: 'emoji' | 'sticker'): never {
	const detail = kitsulanError(error);
	if (error instanceof ConnectError && error.code === Code.PermissionDenied &&
		detail?.fieldViolations.some((v) => v.field === `source_${kind}_id`)) {
		throw fluxerError(request.method, request.path, 403, APIErrorCodes.MISSING_ACCESS, connectErrorText(error));
	}
	const reason = detail?.reason;
	if (reason === ErrorReason.EMOJI_LIMIT || reason === ErrorReason.STICKER_LIMIT) {
		const code = kind === 'emoji' ? APIErrorCodes.MAX_EMOJIS : APIErrorCodes.MAX_STICKERS;
		throw fluxerError(request.method, request.path, 400, code, connectErrorText(error));
	}
	if (error instanceof ConnectError && error.code === Code.NotFound) {
		const code = kind === 'emoji' ? APIErrorCodes.UNKNOWN_EMOJI : APIErrorCodes.UNKNOWN_STICKER;
		throw fluxerError(request.method, request.path, 404, code, connectErrorText(error));
	}
	throw error;
}

export const EXPRESSION_ROUTES: ReadonlyArray<Route> = [
	route('GET', '/emojis/:emoji_id/metadata', metadata),
	route('GET', '/stickers/:sticker_id/metadata', metadata),
	route('GET', '/emojis/:emoji_id/source', source),
	route('GET', '/stickers/:sticker_id/source', source),

	route('POST', '/guilds/:guild_id/emojis/clone', async (request) => {
		const {emoji} = await request.api.guild
			.cloneGuildEmoji(
				{guildId: guildIdOf(request), sourceEmojiId: snowflake(bodyOf(request).source_emoji_id)},
				{signal: request.signal},
			)
			.catch((error: unknown) => cloneError(request, error, 'emoji'));
		if (!emoji) throw invalidField(request, 'source_emoji_id');
		return withUser(emoji, selfCard(request));
	}),

	route('POST', '/guilds/:guild_id/stickers/clone', async (request) => {
		const {sticker} = await request.api.guild
			.cloneGuildSticker(
				{guildId: guildIdOf(request), sourceStickerId: snowflake(bodyOf(request).source_sticker_id)},
				{signal: request.signal},
			)
			.catch((error: unknown) => cloneError(request, error, 'sticker'));
		if (!sticker) throw invalidField(request, 'source_sticker_id');
		return stickerWithUser(sticker, selfCard(request));
	}),

	route('GET', '/guilds/:guild_id/emojis', async (request) => {
		const response = await request.api.guild.listGuildEmojis(
			{guildId: guildIdOf(request)},
			{signal: request.signal},
		);
		const users = new Map(response.users.map((user) => [user.userId, userCard(user)]));
		return response.emojis.map((emoji) => withUser(emoji, users.get(emoji.creatorId) ?? unknownUser(emoji.creatorId)));
	}),

	/**
	 * Пачка: каждый эмодзи грузится сам; не загрузился — в `failed`, остальные уходят ядру одной
	 * командой. Нет права — отказ всей пачке, до загрузки.
	 */
	route('POST', '/guilds/:guild_id/emojis/bulk', async (request) => {
		const guildId = guildIdOf(request);
		const items = bodyOf(request).emojis;
		if (!Array.isArray(items)) throw invalidField(request, 'emojis');
		const ready: Array<{name: string; blake3: Uint8Array}> = [];
		const failed: Array<{name: string; error: string}> = [];
		for (const item of items as ReadonlyArray<Body | null>) {
			const name = typeof item?.name === 'string' ? item.name : '';
			const blob = emojiBlob(item?.image);
			if (blob === null) {
				failed.push({name, error: 'Неверная картинка'});
				continue;
			}
			try {
				const blake3 = await uploadProfileImage(request.api, ProfileImageKind.GUILD_EMOJI, blob, {
					signal: request.signal,
					guildId,
				});
				ready.push({name, blake3});
			} catch (error) {
				if (error instanceof ConnectError && error.code === Code.PermissionDenied) throw error;
				failed.push({name, error: error instanceof ProfileImageUploadFailed ? 'Не удалось загрузить' : reason(error)});
			}
		}
		if (ready.length === 0) return {success: [], failed};
		const response = await request.api.guild.createGuildEmojis({guildId, emojis: ready}, {signal: request.signal});
		const author = selfCard(request);
		return {
			success: response.created.map((emoji) => withUser(emoji, author)),
			failed: [...failed, ...response.failed.map((failure) => ({name: failure.name, error: failure.error?.message ?? ''}))],
		};
	}),

	route('PATCH', '/guilds/:guild_id/emojis/:emoji_id', async (request) => {
		const name = bodyOf(request).name;
		if (typeof name !== 'string') throw invalidField(request, 'name');
		const response = await request.api.guild.updateGuildEmoji(
			{guildId: guildIdOf(request), emojiId: snowflake(request.params.emoji_id), name},
			{signal: request.signal},
		);
		if (response.emoji === undefined) throw invalidField(request, 'name');
		return guildEmoji(response.emoji);
	}),

	route('DELETE', '/guilds/:guild_id/emojis/:emoji_id', async (request) => {
		await request.api.guild.deleteGuildEmoji(
			{guildId: guildIdOf(request), emojiId: snowflake(request.params.emoji_id)},
			{signal: request.signal},
		);
		return undefined;
	}),

	route('GET', '/guilds/:guild_id/stickers', async (request) => {
		const response = await request.api.guild.listGuildStickers(
			{guildId: guildIdOf(request)},
			{signal: request.signal},
		);
		const users = new Map(response.users.map((user) => [user.userId, userCard(user)]));
		return response.stickers.map((sticker) =>
			stickerWithUser(sticker, users.get(sticker.creatorId) ?? unknownUser(sticker.creatorId)),
		);
	}),

	route('POST', '/guilds/:guild_id/stickers', async (request) => {
		const guildId = guildIdOf(request);
		const body = bodyOf(request);
		const blob = emojiBlob(body.image);
		if (blob === null) throw invalidField(request, 'image', 'Неверная картинка');
		const blake3 = await uploadProfileImage(request.api, ProfileImageKind.GUILD_STICKER, blob, {
			signal: request.signal,
			guildId,
		}).catch((error: unknown) => {
			throw error instanceof ProfileImageUploadFailed
				? invalidField(request, 'image', 'Не удалось загрузить картинку')
				: error;
		});
		const response = await request.api.guild.createGuildSticker(
			{
				guildId,
				name: typeof body.name === 'string' ? body.name : '',
				description: typeof body.description === 'string' ? body.description : '',
				tags: body.tags === undefined ? [] : tagsOf(request, body.tags),
				blake3,
			},
			{signal: request.signal},
		);
		if (response.sticker === undefined) throw invalidField(request, 'name');
		return stickerWithUser(response.sticker, selfCard(request));
	}),

	route('PATCH', '/guilds/:guild_id/stickers/:sticker_id', async (request) => {
		const body = bodyOf(request);
		const response = await request.api.guild.updateGuildSticker(
			{
				guildId: guildIdOf(request),
				stickerId: snowflake(request.params.sticker_id),
				...(typeof body.name === 'string' && {name: body.name}),
				...('description' in body && {description: typeof body.description === 'string' ? body.description : ''}),
				...('tags' in body && {replaceTags: true, tags: tagsOf(request, body.tags)}),
			},
			{signal: request.signal},
		);
		if (response.sticker === undefined) throw invalidField(request, 'name');
		return guildSticker(response.sticker);
	}),

	route('DELETE', '/guilds/:guild_id/stickers/:sticker_id', async (request) => {
		await request.api.guild.deleteGuildSticker(
			{guildId: guildIdOf(request), stickerId: snowflake(request.params.sticker_id)},
			{signal: request.signal},
		);
		return undefined;
	}),
];
