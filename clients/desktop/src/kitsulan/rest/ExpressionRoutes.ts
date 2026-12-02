// SPDX-License-Identifier: AGPL-3.0-or-later
// Свои эмодзи и стикеры сообщества (Р292) — вкладки «Эмодзи» и «Стикеры» настроек сообщества: список,
// добавление (эмодзи — пачкой), правка, удаление. Картинку мост грузит в Kitsunebi по паспорту ядра (`GUILD_EMOJI`, право
// `manage_expressions` — отказ до загрузки), команде ядра отдаёт BLAKE3; анимацию ядро узнаёт у
// Kitsunebi. Fluxer шлёт картинку base64 без префикса (обычная — уже PNG 128×128) или data URL (SVG).
// Стикер — так же, паспорт `GUILD_STICKER`. Сами картинки Fluxer берёт по id — `/emojis/{id}` и
// `/stickers/{id}` ядра, без моста.

import {ProfileImageUploadFailed, uploadProfileImage} from '@app/kitsulan/files/ProfileImageUpload';
import {guildEmoji, guildSticker} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {dataUrlBlob} from '@app/kitsulan/rest/ImageFields';
import {type BridgeRequest, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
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

export const EXPRESSION_ROUTES: ReadonlyArray<Route> = [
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
