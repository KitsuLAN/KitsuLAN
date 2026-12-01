// SPDX-License-Identifier: AGPL-3.0-or-later
// Свои эмодзи сообщества (Р292) — вкладка «Эмодзи» настроек сообщества: список, добавление пачкой,
// переименование, удаление. Картинку мост грузит в Kitsunebi по паспорту ядра (`GUILD_EMOJI`, право
// `manage_expressions` — отказ до загрузки), команде ядра отдаёт BLAKE3; анимацию ядро узнаёт у
// Kitsunebi. Fluxer шлёт картинку base64 без префикса (обычная — уже PNG 128×128) или data URL (SVG).
// Сами картинки Fluxer берёт по id — `/emojis/{id}` ядра, без моста.

import {ProfileImageUploadFailed, uploadProfileImage} from '@app/kitsulan/files/ProfileImageUpload';
import {guildEmoji} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {dataUrlBlob} from '@app/kitsulan/rest/ImageFields';
import {type BridgeRequest, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import type {GuildEmojiWithUser} from '@fluxer/schema/src/domains/guild/GuildEmojiSchemas';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {GuildEmoji} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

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

/** Отказ ядра у одного эмодзи — строкой для списка «не добавлены» Fluxer. */
const reason = (error: unknown): string =>
	kitsulanError(error)?.fieldViolations[0]?.description || kitsulanError(error)?.message || String(error);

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
		const context = request.gateway?.translateContext();
		const self = context?.user(context.selfId);
		const author = self !== undefined ? userCard(self) : unknownUser(context?.selfId ?? 0n);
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
];
