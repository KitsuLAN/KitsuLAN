// SPDX-License-Identifier: AGPL-3.0-or-later
// Новостные каналы (Р359): публикация, подписки канала, их число и источник копии — REST Fluxer → ядро.
// Подписка у Fluxer — вебхук «подписчик канала» (тип 2) в канале-получателе: мост показывает подписки ядра
// такими вебхуками. Входящие настраиваются отдельно (Р408).

import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {wireMessage} from '@app/kitsulan/gateway/translate/Message';
import {crosspostOf, followChannel, forgetFollow, rememberFollow} from '@app/kitsulan/news/Crossposts';
import {ticketsFor} from '@app/kitsulan/rest/AttachmentRoutes';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {WebhookTypes} from '@fluxer/constants/src/ChannelConstants';
import type {ChannelFollow} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';

const hexOf = (bytes: Uint8Array): string | null =>
	bytes.length > 0 ? Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('') : null;

/** Подписка — вебхук подписчика Fluxer: имя «Сообщество #канал», значок сообщества — его картинкой. */
function followerWebhook(request: BridgeRequest, follow: ChannelFollow) {
	rememberFollow(id(follow.followId), follow.channelId);
	const creator = requireGateway(request).translateContext().user(follow.creatorId);
	const icon = hexOf(follow.sourceGuildIconBlake3);
	return {
		id: id(follow.followId),
		guild_id: id(follow.guildId),
		channel_id: id(follow.channelId),
		name: `${follow.sourceGuildName} #${follow.sourceChannelName}`,
		avatar: icon,
		type: WebhookTypes.CHANNEL_FOLLOWER,
		user: creator !== undefined ? userCard(creator) : unknownUser(follow.creatorId),
		source_guild: {id: id(follow.sourceGuildId), name: follow.sourceGuildName, icon},
		source_channel: {id: id(follow.sourceChannelId), name: follow.sourceChannelName},
	};
}

export const NEWS_ROUTES: ReadonlyArray<Route> = [
	/** Опубликовать сообщение новостного канала подписчикам; ответ — сообщение с отметкой. */
	route('POST', '/channels/:channel_id/messages/:message_id/crosspost', async (request) => {
		const gateway = requireGateway(request);
		const response = await request.api.message.publishMessage(
			{channelId: snowflake(request.params.channel_id), messageId: snowflake(request.params.message_id)},
			{signal: request.signal},
		);
		if (response.message === undefined) {
			throw fluxerError(request.method, request.path, 502, APIErrorCodes.INTERNAL_SERVER_ERROR, 'Ядро не вернуло сообщение');
		}
		await ticketsFor(request, [response.message]);
		return wireMessage(response.message, {users: [], members: []}, gateway.translateContext());
	}),

	/**
	 * Откуда копия: сообщество-источник для карточки Fluxer. Сведения — из самой копии (имя и значок на
	 * момент доставки); каталога сообществ у KitsuLAN нет.
	 */
	route('GET', '/channels/:channel_id/messages/:message_id/crosspost-source', async (request) => {
		const info = crosspostOf(request.params.message_id);
		if (info === undefined) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_MESSAGE, 'Сообщение не найдено');
		}
		return {
			guild: {
				id: id(info.guildId),
				name: info.guildName,
				icon: hexOf(info.guildIconBlake3),
				banner: null,
				description: null,
				features: [],
				badge_ids: [],
				approximate_member_count: null,
				approximate_presence_count: null,
				discoverable: false,
			},
		};
	}),

	/** Подписать текстовый канал (`webhook_channel_id`) на новостной. */
	route('POST', '/channels/:channel_id/followers', async (request) => {
		const body = (request.body ?? {}) as Record<string, unknown>;
		if (typeof body.webhook_channel_id !== 'string') throw invalidField(request, 'webhook_channel_id');
		const response = await request.api.guild.followChannel(
			{channelId: snowflake(request.params.channel_id), targetChannelId: snowflake(body.webhook_channel_id)},
			{signal: request.signal},
		);
		const follow = response.follow;
		if (follow === undefined) {
			throw fluxerError(request.method, request.path, 502, APIErrorCodes.INTERNAL_SERVER_ERROR, 'Ядро не вернуло подписку');
		}
		rememberFollow(id(follow.followId), follow.channelId);
		return {channel_id: id(follow.sourceChannelId), webhook_id: id(follow.followId)};
	}),

	route('GET', '/channels/:channel_id/follower-stats', async (request) => {
		const response = await request.api.guild.getChannelFollowerStats(
			{channelId: snowflake(request.params.channel_id)},
			{signal: request.signal},
		);
		return {channel_count: response.channelCount, guild_count: response.guildCount};
	}),

	/** Вебхуки канала — его подписки на новостные каналы. */
	route('GET', '/channels/:channel_id/webhooks', async (request) => {
		const response = await request.api.guild.listChannelFollows(
			{channelId: snowflake(request.params.channel_id)},
			{signal: request.signal},
		);
		return response.follows.map((follow) => followerWebhook(request, follow));
	}),

	/** Удалить вебхук — отписать канал; канал подписки мост знает из списка или ответа на подписку. */
	route('DELETE', '/webhooks/:webhook_id', async (request) => {
		const followId = request.params.webhook_id;
		const channelId = followChannel(followId);
		if (channelId === undefined) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_WEBHOOK, 'Подписка не найдена');
		}
		await request.api.guild.deleteChannelFollow({channelId, followId: snowflake(followId)}, {signal: request.signal});
		forgetFollow(followId);
		return undefined;
	}),
];
