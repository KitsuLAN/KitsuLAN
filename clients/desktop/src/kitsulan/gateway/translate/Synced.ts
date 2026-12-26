// SPDX-License-Identifier: AGPL-3.0-or-later
// Synced ядра → READY Fluxer (Ш5.3б).

import type {ReadyPayload} from '@app/features/gateway/events/GatewayReady';
import type {GuildReadyData} from '@app/features/gateway/types/GatewayGuildTypes';
import type {RelationshipWire} from '@app/features/relationship/models/Relationship';
import {accountSettings} from '@app/kitsulan/gateway/translate/AccountSettings';
import {idOrNull, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {directChannel, directGroup, type GuildParts, guildReadyData} from '@app/kitsulan/gateway/translate/Guild';
import {guildSettingsList} from '@app/kitsulan/gateway/translate/Settings';
import {selfUser, unknownUser, userCard, webAuthnCredential} from '@app/kitsulan/gateway/translate/User';
import {hex, id} from '@app/kitsulan/rest/Convert';
import {RelationshipTypes} from '@fluxer/constants/src/UserConstants';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {GuildSync, Synced} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {type Friendship, FriendshipState} from '@kitsulan/proto/kitsulan/relationship/v1/relationship_pb';
import type {ChannelState} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

/** Id сессии для Fluxer — строкой: по нему он отличает новую сессию от продолженной. */
export const sessionIdOf = (synced: Synced): string => hex(synced.sessionId);

export function friendRelationship(f: Friendship, user: UserPartial | undefined): RelationshipWire {
	return {
		id: id(f.userId),
		type: f.state === FriendshipState.FRIEND ? RelationshipTypes.FRIEND :
			f.state === FriendshipState.INCOMING ? RelationshipTypes.INCOMING_REQUEST : RelationshipTypes.OUTGOING_REQUEST,
		...(user !== undefined && {user}),
		nickname: f.nickname || null,
		share_voice_activity: f.shareVoiceActivity ?? null,
		friend_shares_voice_activity: f.friendSharesVoiceActivity === true,
		since: isoFromMs(f.sinceMs),
	};
}

export function blockRelationship(
	userId: bigint,
	user: UserPartial | undefined,
	sinceMs: bigint | number,
): RelationshipWire {
	return {
		id: id(userId),
		type: RelationshipTypes.BLOCKED,
		nickname: null,
		...(user !== undefined && {user}),
		since: isoFromMs(sinceMs),
	};
}

/**
 * Части гильдии из `Synced`: структура, своё участие, счётчики и головы её каналов. Без структуры —
 * `undefined`: она у клиента не изменилась, но локальной базы ещё нет (Ш5.3в), и ядро клиента
 * шлёт нулевые версии — тогда структура приходит всегда.
 */
export function guildPartsOf(sync: GuildSync, channelStates: ReadonlyArray<ChannelState>): GuildParts | undefined {
	const structure = sync.structure;
	if (structure === undefined) return undefined;
	return {
		guild: structure.guild,
		channels: structure.channels,
		roles: structure.roles,
		emojis: structure.emojis,
		stickers: structure.stickers,
		selfMember: sync.selfMember,
		memberCount: sync.memberCount,
		onlineCount: sync.onlineCount,
		channelStates: channelStates.filter((state) => state.guildId === sync.guildId),
		voiceStates: sync.voiceStates,
		threads: sync.threads,
	};
}

/**
 * Снимок сессии. Настройки аккаунта — всегда: без них Fluxer не считает учётную запись загруженной
 * (статус, язык, синхронизация настроек клиента, показ каналов NSFW).
 * `deviceLocale` — язык интерфейса на устройстве, на случай если у аккаунта он не выбран.
 */
export function readyPayload(synced: Synced, deviceLocale: string): ReadyPayload {
	// Без своего пользователя READY Fluxer не примет; ядро такого Synced не шлёт.
	if (synced.user === undefined) throw new Error('Synced без пользователя');
	const self = synced.user;
	const users = new Map(synced.users.map((user) => [user.userId, userCard(user)]));
	for (const group of synced.directGroups) {
		for (const member of group.members) {
			if (member.userId !== self.userId) users.set(member.userId, userCard(member));
		}
	}
	const cardOf = (userId: bigint): UserPartial => users.get(userId) ?? unknownUser(userId);
	const directStates = new Map(
		synced.channelStates.filter((state) => state.guildId === 0n).map((state) => [state.channelId, state]),
	);
	const guilds: Array<GuildReadyData> = [];
	for (const sync of synced.guilds) {
		const parts = guildPartsOf(sync, synced.channelStates);
		const guild = parts !== undefined ? guildReadyData(parts, self) : null;
		if (guild !== null) guilds.push(guild);
	}
	// Маршрут проверяется уже на READY, до первого события шлюза.
	if (synced.visit !== undefined) {
		const visit = guildReadyData(synced.visit, self);
		if (visit !== null) guilds.push(visit);
	}
	return {
		session_id: sessionIdOf(synced),
		stage_channels: true,
		user: selfUser(self, 0n, synced.totpEnabled, synced.about, synced.passkeyMfa),
		guilds,
		pinned_dms: synced.pinnedDirectIds.map(id),
		private_channels: [
			...synced.directChannels.map((channel) =>
				directChannel(channel, cardOf(channel.peerId), directStates.get(channel.channelId)),
			),
			...synced.directGroups.map((group) => directGroup(group, self.userId, directStates.get(group.channelId))),
		],
		users: [...users.values()],
		notes: Object.fromEntries(synced.userNotes.map((entry) => [id(entry.targetId), entry.note])),
		relationships: synced.blocks
			.filter((block) => block.blocked)
			.map((block) => blockRelationship(block.userId, users.get(block.userId), block.updatedAtMs))
			.concat(synced.friendships.map((f) => friendRelationship(f, users.get(f.userId)))),
		read_states: synced.readStates.map((state) => ({
			id: id(state.channelId),
			mention_count: state.mentionCount,
			last_message_id: idOrNull(state.lastReadMessageId),
		})),
		user_guild_settings: guildSettingsList(synced.notificationSettings),
		user_settings: accountSettings(synced.userSettings, deviceLocale),
		// Свои ключи доступа (Ш5.5) — список в настройках безопасности.
		webauthn_credentials: synced.passkeys.map(webAuthnCredential),
	};
}
