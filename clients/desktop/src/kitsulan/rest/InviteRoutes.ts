// SPDX-License-Identifier: AGPL-3.0-or-later
// Инвайты: превью, вступление, создание, списки, отзыв — REST Fluxer → GuildService (шаг 5.2в, часть 3).

import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import ProfileImages from '@app/kitsulan/files/ProfileImages';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {channelType, guildChannel, guildProperties} from '@app/kitsulan/gateway/translate/Guild';
import {userCard} from '@app/kitsulan/gateway/translate/User';
import {knownChannel, notSupported} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {
	type BridgeGateway,
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {InviteTypes} from '@fluxer/constants/src/ChannelConstants';
import type {Channel as WireChannel} from '@fluxer/schema/src/domains/channel/ChannelSchemas';
import type {GuildInvite} from '@fluxer/schema/src/domains/invite/InviteSchemas';
import {type Guild, type Invite, ChannelKind} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

type Body = Readonly<Record<string, unknown>>;

/** Срок жизни инвайта Fluxer — от создания до конца; у ядра — момент конца. */
function maxAge(invite: Invite): number {
	if (invite.expiresAtMs === 0n || invite.createdAtMs === 0n) return 0;
	return Math.round(Number(invite.expiresAtMs - invite.createdAtMs) / 1000);
}

interface InviteParts {
	readonly guild: Guild;
	readonly channel: WireChannel;
	readonly inviter: User | undefined;
	readonly memberCount: number;
	readonly onlineCount: number;
}

/** Инвайт гильдии в форме Fluxer: с гильдией, каналом и счётчиками, для списка — и с учётом. */
function guildInvite(invite: Invite, parts: InviteParts): GuildInvite & {max_age: number} {
	return {
		type: InviteTypes.GUILD,
		code: invite.code,
		allow_visit: invite.allowVisit,
		guild: {...guildProperties(parts.guild), roles: [], visits_enabled: parts.guild.visitsEnabled && invite.allowVisit} as unknown as GuildInvite['guild'],
		channel: parts.channel,
		...(parts.inviter !== undefined && {inviter: userCard(parts.inviter)}),
		expires_at: invite.expiresAtMs > 0n ? isoFromMs(invite.expiresAtMs) : null,
		// Временное членство (паритет 2.2).
		temporary: invite.temporary,
		member_count: parts.memberCount,
		presence_count: parts.onlineCount,
		uses: invite.uses,
		max_uses: invite.maxUses,
		max_age: maxAge(invite),
		...(invite.createdAtMs > 0n && {created_at: isoFromMs(invite.createdAtMs)}),
	};
}

/** Канал инвайта из памяти сессии; не знает — только id и вид. */
function inviteChannel(gateway: BridgeGateway | null, invite: Invite, kind: ChannelKind): WireChannel {
	const known = invite.channelId !== 0n ? gateway?.translateContext().channel(invite.channelId) : undefined;
	if (known !== undefined) return guildChannel(known, undefined, undefined);
	return {id: id(invite.channelId), guild_id: id(invite.guildId), type: channelType(kind)};
}

function sessionGuild(request: BridgeRequest, gateway: BridgeGateway, guildId: bigint): Guild {
	const guild = gateway.translateContext().guild(guildId);
	if (guild === undefined) {
		throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_GUILD, 'Сообщество не найдено');
	}
	return guild;
}

/** Список инвайтов гильдии или канала: гильдия и каналы — из памяти сессии. */
async function listInvites(request: BridgeRequest, guildId: bigint, channelId: bigint) {
	const gateway = requireGateway(request);
	const guild = sessionGuild(request, gateway, guildId);
	const response = await request.api.guild.listInvites({guildId, channelId}, {signal: request.signal});
	const users = new Map(response.users.map((user) => [user.userId, user]));
	return response.invites.map((invite) =>
		guildInvite(invite, {
			guild,
			channel: inviteChannel(gateway, invite, ChannelKind.TEXT),
			inviter: users.get(invite.inviterId),
			memberCount: 0,
			onlineCount: 0,
		}),
	);
}

export const INVITE_ROUTES: ReadonlyArray<Route> = [
	route('PATCH', '/guilds/:guild_id/visits', async (request) => {
		const guildId = snowflake(request.params.guild_id);
		const body = (request.body ?? {}) as Body;
		if (typeof body.enabled !== 'boolean') throw notSupported(request, 'enabled');
		if (typeof body.code === 'string') {
			await request.api.guild.setInviteVisit({guildId, code: body.code, allowVisit: body.enabled}, {signal: request.signal});
		} else {
			await request.api.guild.updateGuild({guildId, visitsEnabled: body.enabled}, {signal: request.signal});
		}
	}),
	route('POST', '/invites/:code/visit', async (request) => {
		const result = await request.api.guild.startVisit({code: request.params.code}, {signal: request.signal});
		const guild_id = id(result.guildId);
		const started_at = isoFromMs(result.startedAtMs);
		return {
			guild_id,
			member: result.member,
			channel_id: result.channelId ? id(result.channelId) : undefined,
			visit: result.member ? null : {guild_id, source: 1, started_at, opened_at: started_at},
		};
	}),
	route('POST', '/users/@me/guild-visits/:guild_id/join', async (request) => {
		await request.api.guild.joinVisit({guildId: snowflake(request.params.guild_id)}, {signal: request.signal});
	}),
	route('DELETE', '/users/@me/guild-visits/:guild_id', async (request) => {
		await request.api.guild.endVisit({guildId: snowflake(request.params.guild_id)}, {signal: request.signal});
	}),
	/** Превью до вступления; без сессии тоже. */
	route('GET', '/invites/:code', async (request) => {
		const response = await request.api.guild.getInvite({code: request.params.code}, {signal: request.signal});
		const invite = response.invite;
		const guild = response.preview?.guild;
		if (invite === undefined || guild === undefined) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_INVITE, 'Инвайт недействителен');
		}
		// Значок и заставка — и до входа: адреса с паспортом на один файл (Р289).
		ProfileImages.rememberPublic(response.publicImages);
		return guildInvite(invite, {
			guild,
			channel: inviteChannel(request.gateway, invite, response.preview?.channelKind ?? ChannelKind.TEXT),
			inviter: response.inviter,
			memberCount: response.preview?.memberCount ?? 0,
			onlineCount: response.preview?.onlineCount ?? 0,
		});
	}),

	/** Вступить; гильдия придёт событием `GuildCreated`, Fluxer перейдёт по превью. */
	route('POST', '/invites/:code', async (request) => {
		await request.api.guild.joinByInvite({code: request.params.code}, {signal: request.signal});
		return undefined;
	}),

	/** Временное членство — с остальной модерацией паритета 2.2 (`Capabilities.moderationExtras`). */
	route('POST', '/channels/:channel_id/invites', async (request) => {
		const gateway = requireGateway(request);
		const channelId = snowflake(request.params.channel_id);
		const {channel} = knownChannel(request, gateway, channelId);
		const body = (request.body ?? {}) as Body;
		if (body.temporary === true && !KitsulanCapabilities.moderationExtras) {
			throw notSupported(request, 'временное членство');
		}
		const response = await request.api.guild.createInvite(
			{
				guildId: channel.guildId,
				channelId,
				expiresInS: typeof body.max_age === 'number' ? body.max_age : 0,
				maxUses: typeof body.max_uses === 'number' ? body.max_uses : 0,
				temporary: body.temporary === true,
			},
			{signal: request.signal},
		);
		const invite = response.invite;
		if (invite === undefined) {
			throw fluxerError(request.method, request.path, 502, APIErrorCodes.INTERNAL_SERVER_ERROR, 'Ядро не вернуло инвайт');
		}
		const self = gateway.translateContext().user(gateway.translateContext().selfId);
		return guildInvite(invite, {
			guild: sessionGuild(request, gateway, channel.guildId),
			channel: guildChannel(channel, undefined, undefined),
			inviter: self,
			memberCount: 0,
			onlineCount: 0,
		});
	}),

	route('GET', '/channels/:channel_id/invites', async (request) => {
		const gateway = requireGateway(request);
		const channelId = snowflake(request.params.channel_id);
		const {channel} = knownChannel(request, gateway, channelId);
		return listInvites(request, channel.guildId, channelId);
	}),

	route('GET', '/guilds/:guild_id/invites', (request) => listInvites(request, snowflake(request.params.guild_id), 0n)),

	/** Уже отозванный — тоже успех (docs/contracts/transport.md § 1.2). */
	route('DELETE', '/invites/:code', async (request) => {
		await request.api.guild
			.revokeInvite({code: request.params.code}, {signal: request.signal})
			.catch((error: unknown) => {
				if (!(error instanceof ConnectError) || error.code !== Code.NotFound) throw error;
			});
		return undefined;
	}),
];
