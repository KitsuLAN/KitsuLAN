// SPDX-License-Identifier: AGPL-3.0-or-later
// Ready ядра → READY Fluxer.

import type {ReadyPayload} from '@app/features/gateway/events/GatewayReady';
import type {GuildReadyData} from '@app/features/gateway/types/GatewayGuildTypes';
import type {RelationshipWire} from '@app/features/relationship/models/Relationship';
import {accountSettings} from '@app/kitsulan/gateway/translate/AccountSettings';
import {idOrNull, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {directChannel, guildReadyData} from '@app/kitsulan/gateway/translate/Guild';
import {guildSettingsList} from '@app/kitsulan/gateway/translate/Settings';
import {selfUser, unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {hex, id} from '@app/kitsulan/rest/Convert';
import {RelationshipTypes} from '@fluxer/constants/src/UserConstants';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {Ready} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';

/** Id сессии для Fluxer — строкой: по нему он отличает новую сессию от продолженной. */
export const sessionIdOf = (ready: Ready): string => hex(ready.sessionId);

/** Блокировка — отношение «заблокирован» Fluxer. Друзей и заявок у KitsuLAN нет. */
export function blockRelationship(
	userId: bigint,
	user: UserPartial | undefined,
	sinceMs: bigint | number,
): RelationshipWire {
	return {
		id: id(userId),
		type: RelationshipTypes.BLOCKED,
		...(user !== undefined && {user}),
		since: isoFromMs(sinceMs),
	};
}

/**
 * Снимок сессии. Настройки аккаунта — всегда: без них Fluxer не считает учётную запись загруженной
 * (статус, язык, синхронизация настроек клиента). Показ NSFW ядра Fluxer положить некуда.
 * `deviceLocale` — язык интерфейса на устройстве, на случай если у аккаунта он не выбран.
 */
export function readyPayload(ready: Ready, deviceLocale: string): ReadyPayload {
	// Без своего пользователя READY Fluxer не примет; ядро такого Ready не шлёт.
	if (ready.user === undefined) throw new Error('Ready без пользователя');
	const self = ready.user;
	const users = new Map(ready.users.map((user) => [user.userId, userCard(user)]));
	const cardOf = (userId: bigint): UserPartial => users.get(userId) ?? unknownUser(userId);
	const directStates = new Map(ready.directChannelStates.map((state) => [state.channelId, state]));
	const guilds: Array<GuildReadyData> = [];
	for (const snapshot of ready.guilds) {
		const guild = guildReadyData(snapshot, self);
		if (guild !== null) guilds.push(guild);
	}
	return {
		session_id: sessionIdOf(ready),
		user: selfUser(self),
		guilds,
		private_channels: ready.directChannels.map((channel) =>
			directChannel(channel, cardOf(channel.peerId), directStates.get(channel.channelId)),
		),
		users: [...users.values()],
		relationships: ready.blocks.map((block) =>
			blockRelationship(block.userId, users.get(block.userId), block.updatedAtMs),
		),
		read_states: ready.readStates.map((state) => ({
			id: id(state.channelId),
			mention_count: state.mentionCount,
			last_message_id: idOrNull(state.lastReadMessageId),
		})),
		user_guild_settings: guildSettingsList(ready.notificationSettings),
		user_settings: accountSettings(ready.userSettings, deviceLocale),
	};
}
