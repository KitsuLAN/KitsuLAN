// SPDX-License-Identifier: AGPL-3.0-or-later
// События ядра → события шлюза Fluxer. Одно событие ядра может дать несколько событий Fluxer
// (категория и наследующие её каналы) или ни одного (Fluxer такого не знает).

import {accountSettings} from '@app/kitsulan/gateway/translate/AccountSettings';
import {profileConnection} from '@app/kitsulan/gateway/translate/Connections';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {fluxerCustomStatus} from '@app/kitsulan/gateway/translate/CustomStatus';
import {type Dispatch, dispatch, type TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {
	channelType,
	directChannel,
	directGroup,
	guildChannel,
	guildEmoji,
	guildMember,
	guildProperties,
	guildReadyData,
	guildSticker,
	role,
	voiceState,
} from '@app/kitsulan/gateway/translate/Guild';
import {reactionEmoji, wireMessage} from '@app/kitsulan/gateway/translate/Message';
import {
	threadChannel,
	threadMember,
	threadMemberWithGuild,
	threadType,
} from '@app/kitsulan/gateway/translate/Thread';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {blockRelationship, friendRelationship} from '@app/kitsulan/gateway/translate/Synced';
import {guildSettings, withRow} from '@app/kitsulan/gateway/translate/Settings';
import {
	fluxerStatus,
	selfSecurityUpdate,
	ownProfile,
	selfUpdate,
	userCard,
	userRef,
	webAuthnCredential,
} from '@app/kitsulan/gateway/translate/User';
import {id} from '@app/kitsulan/rest/Convert';
import {CALL_E2EE_MARKER} from '@app/kitsulan/voice/e2ee/CallE2EE';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {
	type Event,
	type MemberListGroup,
	MemberListGroupKind,
	type MemberListOp,
	type MemberListRow,
} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {type Channel, ChannelKind} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';

const guildIdOrNothing = (guildId: bigint): {guild_id?: string} => (guildId !== 0n ? {guild_id: id(guildId)} : {});

/** Группа списка участников → id группы Fluxer: роль, `online` или `offline`. */
function listGroup(group: MemberListGroup): {id: string; count: number} {
	const groupId =
		group.kind === MemberListGroupKind.ROLE
			? id(group.roleId)
			: group.kind === MemberListGroupKind.ONLINE
				? 'online'
				: 'offline';
	return {id: groupId, count: group.count};
}

/**
 * Строка списка участников → элемент SYNC Fluxer: заголовок группы или участник со статусом и
 * статус-текстом (Р293).
 */
function listItem(row: MemberListRow) {
	switch (row.kind.case) {
		case 'group':
			return {group: listGroup(row.kind.value)};
		case 'member': {
			const {member, user, status, mobile, customStatus} = row.kind.value;
			if (member === undefined || user === undefined) return null;
			const presence = {status: fluxerStatus(status), mobile, custom_status: fluxerCustomStatus(customStatus)};
			return {member: {...guildMember(member, userCard(user)), presence}};
		}
		default:
			return null;
	}
}

/**
 * Операция по строке списка (Р372) → операция Fluxer. Вставленная строка вне окна приходит пустой —
 * `{}`. Операция новее клиента — `UNKNOWN`: Fluxer отвергнет кадр и перезапросит окно целиком.
 */
function listOp(op: MemberListOp) {
	switch (op.op.case) {
		case 'insert':
			return {op: 'INSERT', index: op.index, item: listItem(op.op.value) ?? {}};
		case 'update':
			return {op: 'UPDATE', index: op.index, item: listItem(op.op.value) ?? {}};
		case 'delete':
			return {op: 'DELETE', index: op.index};
		default:
			return {op: 'UNKNOWN', index: op.index};
	}
}

/**
 * Канал и каналы, которые наследуют его переопределения: у Fluxer наследования нет, и смена прав
 * категории — это смена прав каждого такого канала.
 */
function channelUpdates(channel: Channel, context: TranslateContext): Array<Dispatch> {
	const updates = [dispatch('CHANNEL_UPDATE', guildChannel(channel, context.channel(channel.parentId), undefined))];
	if (channel.kind === ChannelKind.CATEGORY) {
		for (const child of context.children(channel.channelId)) {
			if (child.overwrites.length > 0) continue;
			updates.push(dispatch('CHANNEL_UPDATE', guildChannel(child, channel, undefined)));
		}
	}
	return updates;
}

/** События веток (Р360) → события Fluxer. */
function threadEvent(event: Event, context: TranslateContext): Array<Dispatch> {
	const kind = event.kind;
	switch (kind.case) {
		case 'threadCreated': {
			const thread = kind.value.thread;
			if (thread === undefined) return [];
			return [dispatch('THREAD_CREATE', {...threadChannel(thread), newly_created: kind.value.newlyCreated})];
		}
		case 'threadUpdated': {
			const thread = kind.value.thread;
			return thread !== undefined ? [dispatch('THREAD_UPDATE', threadChannel(thread))] : [];
		}
		case 'threadDeleted': {
			const {guildId, threadId, parentId} = kind.value;
			const known = context.thread(threadId);
			return [
				dispatch('THREAD_DELETE', {
					id: id(threadId),
					guild_id: id(guildId),
					parent_id: id(parentId),
					type: threadType(known?.kind ?? 0),
				}),
			];
		}
		case 'threadMemberUpdated': {
			const member = kind.value.member;
			if (member === undefined) return [];
			// Вышел или убрали — у Fluxer это участники ветки без себя.
			if (member.joinedAtMs === 0n) {
				const thread = context.thread(member.threadId);
				return [
					dispatch('THREAD_MEMBERS_UPDATE', {
						id: id(member.threadId),
						guild_id: id(kind.value.guildId),
						member_count: thread?.memberCount ?? 0,
						removed_member_ids: [id(member.userId)],
					}),
				];
			}
			return [dispatch('THREAD_MEMBER_UPDATE', {...threadMember(member), guild_id: id(kind.value.guildId)})];
		}
		case 'threadMembersUpdated': {
			const {guildId, threadId, memberCount, added, removedUserIds} = kind.value;
			return [
				dispatch('THREAD_MEMBERS_UPDATE', {
					id: id(threadId),
					guild_id: id(guildId),
					member_count: memberCount,
					added_members: added.flatMap((entry) => {
						const member = threadMemberWithGuild(entry, context);
						return member !== null ? [{...member, member: member.member ?? undefined}] : [];
					}),
					removed_member_ids: removedUserIds.map(id),
				}),
			];
		}
		case 'threadListSync': {
			const {guildId, threads} = kind.value;
			return [
				dispatch('THREAD_LIST_SYNC', {
					guild_id: id(guildId),
					threads: threads.map(threadChannel),
					members: threads.flatMap((thread) =>
						thread.selfMember !== undefined ? [threadMember(thread.selfMember)] : [],
					),
				}),
			];
		}
		case 'threadMemberList': {
			const {guildId, threadId, members} = kind.value;
			return [
				dispatch('THREAD_MEMBER_LIST_UPDATE', {
					guild_id: id(guildId),
					thread_id: id(threadId),
					members: members.flatMap((entry) => {
						const member = threadMemberWithGuild(entry, context);
						return member !== null
							? [{user_id: member.user_id ?? '', join_timestamp: member.join_timestamp, flags: member.flags, member: member.member}]
							: [];
					}),
				}),
			];
		}
		default:
			return [];
	}
}

export function translateEvent(event: Event, context: TranslateContext): Array<Dispatch> {
	const kind = event.kind;
	switch (kind.case) {
		case 'guildCreated': {
			const snapshot = kind.value.snapshot;
			const guild = snapshot !== undefined ? guildReadyData(snapshot, context.user(context.selfId)) : null;
			return guild !== null ? [dispatch('GUILD_CREATE', guild)] : [];
		}
		case 'guildUpdated': {
			const guild = kind.value.guild;
			if (guild === undefined) return [];
			const counts = context.guildCounts(guild.guildId);
			return [
				dispatch('GUILD_UPDATE', {
					...guildProperties(guild),
					...(counts !== undefined
						? {member_count: counts.memberCount, online_count: counts.onlineCount}
						: {}),
				}),
			];
		}
		case 'guildDeleted':
			return [dispatch('GUILD_DELETE', {id: id(kind.value.guildId), unavailable: kind.value.unavailable})];

		case 'channelCreated': {
			const {channel, state} = kind.value;
			if (channel === undefined) return [];
			return [dispatch('CHANNEL_CREATE', guildChannel(channel, context.channel(channel.parentId), state))];
		}
		case 'channelUpdated': {
			const channel = kind.value.channel;
			return channel !== undefined ? channelUpdates(channel, context) : [];
		}
		case 'channelDeleted': {
			const {guildId, channelId} = kind.value;
			const known = context.channel(channelId);
			return [
				dispatch('CHANNEL_DELETE', {
					id: id(channelId),
					type: known !== undefined ? channelType(known.kind) : ChannelTypes.GUILD_TEXT,
					guild_id: id(guildId),
				}),
			];
		}

		case 'roleCreated':
		case 'roleUpdated': {
			const source = kind.value.role;
			if (source === undefined) return [];
			const data = {guild_id: id(source.guildId), role: role(source)};
			return [kind.case === 'roleCreated' ? dispatch('GUILD_ROLE_CREATE', data) : dispatch('GUILD_ROLE_UPDATE', data)];
		}
		case 'roleDeleted':
			return [dispatch('GUILD_ROLE_DELETE', {guild_id: id(kind.value.guildId), role_id: id(kind.value.roleId)})];
		case 'guildStickersUpdated':
			return [
				dispatch('GUILD_STICKERS_UPDATE', {
					guild_id: id(kind.value.guildId),
					stickers: kind.value.stickers.map(guildSticker),
				}),
			];
		case 'guildEmojisUpdated':
			return [
				dispatch('GUILD_EMOJIS_UPDATE', {
					guild_id: id(kind.value.guildId),
					emojis: kind.value.emojis.map(guildEmoji),
				}),
			];

		case 'memberAdded': {
			const {member, user} = kind.value;
			if (member === undefined || user === undefined) return [];
			return [dispatch('GUILD_MEMBER_ADD', {...guildMember(member, userCard(user)), guild_id: id(member.guildId)})];
		}
		case 'memberUpdated': {
			// Участника, чьей карточки сессия не видела, нет и у Fluxer: обновлять нечего.
			const member = kind.value.member;
			const user = member !== undefined ? context.user(member.userId) : undefined;
			if (member === undefined || user === undefined) return [];
			return [dispatch('GUILD_MEMBER_UPDATE', {...guildMember(member, userCard(user)), guild_id: id(member.guildId)})];
		}
		case 'memberRemoved': {
			// Карточку ядро не шлёт; без неё Fluxer завёл бы пустого пользователя.
			const user = context.user(kind.value.userId);
			if (user === undefined) return [];
			return [dispatch('GUILD_MEMBER_REMOVE', {guild_id: id(kind.value.guildId), user: userCard(user)})];
		}
		case 'membersChunk': {
			const chunk = kind.value;
			const request = context.memberRequest(chunk.nonce);
			const users = new Map(chunk.users.map((user) => [user.userId, user]));
			const members = [];
			for (const member of chunk.members) {
				const user = users.get(member.userId) ?? context.user(member.userId);
				if (user !== undefined) members.push(guildMember(member, userCard(user)));
			}
			// У ядра — признак последнего куска ответа, у Fluxer — номер и число кусков на весь
			// его запрос, даже если ядру ушло несколько.
			const index = request?.chunkIndex ?? 0;
			const last = chunk.done && (request?.openParts ?? 1) <= 1;
			return [
				dispatch('GUILD_MEMBERS_CHUNK', {
					guild_id: id(chunk.guildId),
					members,
					chunk_index: index,
					chunk_count: last ? index + 1 : index + 2,
					presences: chunk.presences.map((presence) => ({
						user: userRef(presence.userId),
						status: fluxerStatus(presence.status),
						mobile: presence.mobile,
						custom_status: fluxerCustomStatus(presence.customStatus),
					})),
					...(request?.nonce !== undefined && {nonce: request.nonce}),
				}),
			];
		}

		case 'memberListUpdate': {
			const update = kind.value;
			const list = {
				guild_id: id(update.guildId),
				id: id(update.listId),
				channel_id: id(update.channelId),
				member_count: update.memberCount,
				online_count: update.onlineCount,
				groups: update.groups.map(listGroup),
			};
			// Строку без участника (схема новее клиента) не выбросить: сдвинулись бы индексы.
			const syncs = update.syncs.map((sync) => ({
				op: 'SYNC',
				range: [sync.range?.start ?? 0, sync.range?.end ?? 0] as [number, number],
				items: sync.rows.map((row) => listItem(row) ?? {}),
			}));
			if (update.version === 0) return [dispatch('GUILD_MEMBER_LIST_UPDATE', {...list, ops: syncs})];
			// Построчно (Р372): применяет и проверяет кадр `MemberListOrdered` Fluxer. Новые диапазоны
			// (`syncs`) — после операций: они уже в итоговом виде.
			return [
				dispatch('GUILD_MEMBER_LIST_UPDATE', {
					...list,
					version: update.version,
					...(update.base !== undefined ? {base: update.base} : {}),
					ranges: update.ranges.map((range) => [range.start, range.end]),
					ops: [...update.ops.map(listOp), ...syncs],
				}),
			];
		}

		case 'messageCreated':
		case 'messageUpdated': {
			const {message, users, members} = kind.value;
			if (message === undefined) return [];
			const data = wireMessage(message, {users, members}, context);
			return [kind.case === 'messageCreated' ? dispatch('MESSAGE_CREATE', data) : dispatch('MESSAGE_UPDATE', data)];
		}
		case 'messagesDeleted': {
			const {guildId, channelId, messageIds} = kind.value;
			const where = {channel_id: id(channelId), ...guildIdOrNothing(guildId)};
			if (messageIds.length === 1) return [dispatch('MESSAGE_DELETE', {id: id(messageIds[0]), ...where})];
			return [dispatch('MESSAGE_DELETE_BULK', {ids: messageIds.map(id), ...where})];
		}
		case 'reactionUpdated': {
			const {guildId, channelId, messageId, userId, emoji, added, count} = kind.value;
			const where = {channel_id: id(channelId), message_id: id(messageId), emoji: reactionEmoji(emoji)};
			const data = {...where, user_id: id(userId), ...guildIdOrNothing(guildId)};
			if (added) return [dispatch('MESSAGE_REACTION_ADD', data)];
			// Fluxer считает число сам, по одному; ноль у ядра убирает эмодзи, даже если счёт клиента разошёлся.
			const removed = dispatch('MESSAGE_REACTION_REMOVE', data);
			return count === 0 ? [removed, dispatch('MESSAGE_REACTION_REMOVE_EMOJI', where)] : [removed];
		}
		case 'reactionsCleared': {
			// Модератор снял все реакции или все одним эмодзи (Р294).
			const {guildId, channelId, messageId, emoji} = kind.value;
			const where = {channel_id: id(channelId), message_id: id(messageId), ...guildIdOrNothing(guildId)};
			if (emoji === '') return [dispatch('MESSAGE_REACTION_REMOVE_ALL', where)];
			return [dispatch('MESSAGE_REACTION_REMOVE_EMOJI', {...where, emoji: reactionEmoji(emoji)})];
		}
		case 'pinUpdated': {
			// Сообщения в событии нет — только признак; список закреплённых Fluxer перечитает сам.
			const {guildId, channelId, messageId, pinnedAtMs} = kind.value;
			const pinned = pinnedAtMs !== 0n;
			return [
				dispatch('MESSAGE_UPDATE', {id: id(messageId), channel_id: id(channelId), ...guildIdOrNothing(guildId), pinned}),
				dispatch('CHANNEL_PINS_UPDATE', {
					channel_id: id(channelId),
					last_pin_timestamp: pinned ? isoFromMs(pinnedAtMs) : null,
				}),
			];
		}
		case 'readStateUpdated': {
			const state = kind.value.readState;
			if (state === undefined) return [];
			return [
				dispatch('MESSAGE_ACK', {
					channel_id: id(state.channelId),
					message_id: id(state.lastReadMessageId),
					mention_count: state.mentionCount,
				}),
			];
		}

		case 'userUpdated': {
			const user = kind.value.user;
			if (user === undefined) return [];
			// Свою запись Fluxer обновляет, только если в событии есть поля учётной записи. О себе ядро
			// присылает и «о себе» с местоимениями (Р293); в чужих событиях их нет — и в карточке тоже.
			if (user.userId !== context.selfId) return [dispatch('USER_UPDATE', userCard(user))];
			const about = kind.value.about;
			return [
				dispatch('USER_UPDATE', {
					...selfUpdate(user),
					...(about !== undefined && ownProfile(about)),
				}),
			];
		}
		case 'accountSecurityUpdated': {
			// Способы входа изменились: код из приложения (Ш5.5а) — своя запись целиком, ключи (Ш5.5) —
			// список целиком.
			const passkeys = dispatch('WEBAUTHN_CREDENTIALS_UPDATE', kind.value.passkeys.map(webAuthnCredential));
			const self = context.user(context.selfId);
			if (self === undefined) return [passkeys];
			return [dispatch('USER_UPDATE', selfSecurityUpdate(self, kind.value.totpEnabled, kind.value.passkeyMfa)), passkeys];
		}
		case 'connectionsChanged':
			return [dispatch('USER_CONNECTIONS_UPDATE', {connections: kind.value.connections.map(profileConnection)})];
		case 'savedMediaChanged':
			return [dispatch('SAVED_MEDIA_CHANGED', {})];
		case 'entranceSoundsChanged':
			return [dispatch('ENTRANCE_SOUNDS_CHANGED', {})];
		case 'entranceSoundPlay': {
			const sound = kind.value;
			return [dispatch('ENTRANCE_SOUND_PLAY', {
				...guildIdOrNothing(sound.guildId),
				channel_id: id(sound.channelId),
				user_id: id(sound.userId),
				sound_id: id(sound.soundId),
				hash: sound.hash,
				duration_ms: sound.durationMs,
				content_type: 'audio/wav',
				url: `/users/@me/entrance-audio/${id(sound.soundId)}?ticket=${encodeURIComponent(sound.ticket)}`,
			})];
		}
		case 'profileInvalidated':
			return [dispatch('PROFILE_INVALIDATED', {user_id: id(kind.value.userId)})];
		case 'instanceBadgesChanged':
			return [dispatch('INSTANCE_BADGES_CHANGED', {})];
		case 'userNoteUpdated':
			return [dispatch('USER_NOTE_UPDATE', {id: id(kind.value.targetId), note: kind.value.note})];
		case 'inboxChanged':
			return [dispatch('INBOX_CHANGED', {
				bookmarks: kind.value.bookmarksChanged,
				dismissed: kind.value.dismissedIds.map(id),
			})];
		case 'notificationSettingsUpdated': {
			const row = kind.value.settings;
			if (row === undefined) return [];
			const rows = withRow(context.notifications(row.guildId), row);
			return [dispatch('USER_GUILD_SETTINGS_UPDATE', guildSettings(row.guildId, rows))];
		}
		case 'userSettingsUpdated': {
			// Fluxer заменяет настройки целиком: событие несёт их все.
			const settings = kind.value.settings;
			if (settings === undefined) return [];
			return [dispatch('USER_SETTINGS_UPDATE', accountSettings(settings, context.deviceLocale))];
		}

		case 'directPinsUpdated':
			return [dispatch('USER_PINNED_DMS_UPDATE', kind.value.channelIds.map(id))];

		case 'directGroupChanged': {
			const {channelId, group} = kind.value;
			if (!group) return [dispatch('CHANNEL_DELETE', {id: id(channelId), type: ChannelTypes.GROUP_DM})];
			return [
				...group.members.filter((member) => member.userId !== context.selfId)
					.map((member) => dispatch('USER_UPDATE', userCard(member))),
				dispatch(context.directGroup(channelId) ? 'CHANNEL_UPDATE' : 'CHANNEL_CREATE', directGroup(group, context.selfId)),
			];
		}
		case 'directChannelClosed':
			return [dispatch('CHANNEL_DELETE', {id: id(kind.value.channelId), type: ChannelTypes.DM})];
		case 'directChannelCreated': {
			const {channel, state, peer} = kind.value;
			if (channel === undefined) return [];
			const card = peer !== undefined ? userCard(peer) : userRef(channel.peerId);
			return [dispatch('CHANNEL_CREATE', directChannel(channel, card, state))];
		}
		case 'directChannelUpdated':
			// Меняется только `can_send`, а его Fluxer положить некуда: отказ придёт при отправке.
			return [];
		case 'friendshipUpdated': {
			const f = kind.value;
			if (!f.user) return [dispatch('RELATIONSHIP_REMOVE', {id: id(f.userId)})];
			const relationship = friendRelationship(f, userCard(f.user));
			return context.isFriend(f.userId)
				? [dispatch('RELATIONSHIP_UPDATE', relationship)]
				: [dispatch('RELATIONSHIP_ADD', relationship)];
		}
		case 'blockUpdated': {
			const {userId, blocked} = kind.value;
			if (!blocked) return [dispatch('RELATIONSHIP_REMOVE', {id: id(userId)})];
			const user = context.user(userId);
			return [dispatch('RELATIONSHIP_ADD', blockRelationship(userId, user && userCard(user), context.nowMs))];
		}

		case 'presenceUpdated': {
			const presence = kind.value.presence;
			if (presence === undefined) return [];
			// Присутствие одно на пользователя (Р21), без гильдии; `mobile` — значок телефона (29.11),
			// статус-текст — Р293.
			return [
				dispatch('PRESENCE_UPDATE', {
					user: userRef(presence.userId),
					status: fluxerStatus(presence.status),
					mobile: presence.mobile,
					custom_status: fluxerCustomStatus(presence.customStatus),
				}),
			];
		}
		case 'typingStarted': {
			const {guildId, channelId, userId} = kind.value;
			return [
				dispatch('TYPING_START', {
					channel_id: id(channelId),
					user_id: id(userId),
					timestamp: Math.floor(context.nowMs / 1000),
					...guildIdOrNothing(guildId),
				}),
			];
		}
		// Голос (Ш7). Отказ войти — не событие Fluxer, а ошибка шлюза: её шлёт сокет.
		case 'voiceStateUpdated': {
			const state = kind.value.state;
			return state === undefined ? [] : [dispatch('VOICE_STATE_UPDATE', voiceState(state))];
		}
		case 'voiceServerUpdated': {
			const {token, endpoint, connectionId, guildId, channelId, e2ee} = kind.value;
			return [
				dispatch('VOICE_SERVER_UPDATE', {
					token,
					endpoint,
					connection_id: id(connectionId),
					...guildIdOrNothing(guildId),
					channel_id: id(channelId),
					e2ee_key: e2ee ? CALL_E2EE_MARKER : null,
				}),
			];
		}
		// Ветки (Р360) — только при включённых ветках: иначе сообщество для Fluxer без веток.
		case 'threadCreated':
		case 'threadUpdated':
		case 'threadDeleted':
		case 'threadMemberUpdated':
		case 'threadMembersUpdated':
		case 'threadListSync':
		case 'threadMemberList':
			return KitsulanCapabilities.threads ? threadEvent(event, context) : [];

		case 'guildCountsUpdated': {
			const {guildId, memberCount, onlineCount} = kind.value;
			return [
				dispatch('GUILD_COUNTS_UPDATE', {
					counts: [{guild_id: id(guildId), member_count: memberCount, online_count: onlineCount}],
				}),
			];
		}
		default:
			// Событие новой схемы, которого клиент не знает (§ 3): пропустить.
			return [];
	}
}
