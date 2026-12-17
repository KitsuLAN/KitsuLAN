// SPDX-License-Identifier: AGPL-3.0-or-later
// Что переводчик отдаёт Fluxer (событие его шлюза) и что ему нужно знать сверх кадра.

import type {ConnectionListResponse} from '@fluxer/schema/src/domains/connection/ConnectionSchemas';
import type {EntranceSoundPlayPayload} from '@app/features/voice/events/EntranceSoundPlay';
import type {UserNoteUpdatePayload} from '@app/features/user/events/UserNoteUpdate';
import type {ForumUnreadsPayload} from '@app/features/forum/state/ForumReadState';
import type {ChannelWire} from '@app/features/channel/models/Channel';
import type {ChannelDeletePayload} from '@app/features/channel/events/ChannelDelete';
import type {ChannelPinsUpdatePayload} from '@app/features/channel/events/ChannelPinsUpdate';
import type {ChannelUpdatePayload} from '@app/features/channel/events/ChannelUpdate';
import type {ReadyPayload} from '@app/features/gateway/events/GatewayReady';
import type {GuildReadyData} from '@app/features/gateway/types/GatewayGuildTypes';
import type {VoiceState} from '@app/features/gateway/types/GatewayVoiceTypes';
import type {PresenceRecord} from '@app/features/gateway/types/GatewayPresenceTypes';
import type {GuildCountsUpdatePayload} from '@app/features/guild/events/GuildCountsUpdate';
import type {GuildDeletePayload} from '@app/features/guild/events/GuildDelete';
import type {GuildEmojisUpdatePayload} from '@app/features/guild/events/GuildEmojisUpdate';
import type {GuildStickersUpdatePayload} from '@app/features/guild/events/GuildStickersUpdate';
import type {GuildMemberAddPayload} from '@app/features/guild/events/GuildMemberAdd';
import type {GuildMemberListUpdatePayload} from '@app/features/guild/events/GuildMemberListUpdate';
import type {GuildMemberRemovePayload} from '@app/features/guild/events/GuildMemberRemove';
import type {GuildMemberUpdatePayload} from '@app/features/guild/events/GuildMemberUpdate';
import type {GuildRoleCreatePayload} from '@app/features/guild/events/GuildRoleCreate';
import type {GuildRoleDeletePayload} from '@app/features/guild/events/GuildRoleDelete';
import type {GuildRoleUpdatePayload} from '@app/features/guild/events/GuildRoleUpdate';
import type {MessageAckPayload} from '@app/features/messaging/events/MessageAck';
import type {GatewayCallData} from '@app/features/voice/state/CallStateMachine';
import type {ThreadDeletePayload, ThreadListSyncPayload} from '@app/features/threads/state/ChannelThreads';
import type {ThreadMemberListPayload} from '@app/features/threads/state/ThreadRoster';
import type {ThreadMemberResponse} from '@fluxer/schema/src/domains/channel/ThreadSchemas';
import type {RelationshipWire} from '@app/features/relationship/models/Relationship';
import type {UserUpdatePayload} from '@app/features/user/events/UserUpdate';
import type {WebAuthnCredential} from '@app/features/user/state/WebAuthnCredentials';
import type {GatewayGuildSettings} from '@app/features/user/state/UserGuildSettings';
import type {Channel as WireChannel} from '@fluxer/schema/src/domains/channel/ChannelSchemas';
import type {GuildMemberData} from '@fluxer/schema/src/domains/guild/GuildMemberSchemas';
import type {Guild as WireGuild} from '@fluxer/schema/src/domains/guild/GuildResponseSchemas';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import type {UserSettingsResponse} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {DirectChannel} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import type {Channel, Guild, Member} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {NotificationSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import type {Thread} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';

// Формы, которые обработчики Fluxer объявляют у себя, не выставляя наружу.

export interface MessageDeleteData {
	readonly id: string;
	readonly channel_id: string;
	readonly guild_id?: string;
}

export interface MessageDeleteBulkData {
	readonly ids: ReadonlyArray<string>;
	readonly channel_id: string;
	readonly guild_id?: string;
}

export interface TypingStartData {
	readonly channel_id: string;
	readonly user_id: string;
	/** Секунды Unix. */
	readonly timestamp: number;
	readonly guild_id?: string;
}

/** Эмодзи реакции у Fluxer: у Unicode-эмодзи id нет; свой эмодзи сообщества (Р292) — с id. */
export interface ReactionEmojiData {
	readonly id: string | null;
	readonly name: string;
	readonly animated?: boolean;
}

export interface MessageReactionData {
	readonly user_id: string;
	readonly channel_id: string;
	readonly message_id: string;
	readonly emoji: ReactionEmojiData;
	readonly guild_id?: string;
}

export interface MessageReactionRemoveEmojiData {
	readonly channel_id: string;
	readonly message_id: string;
	readonly emoji: ReactionEmojiData;
}

export interface MessageReactionRemoveAllData {
	readonly channel_id: string;
	readonly message_id: string;
	readonly guild_id?: string;
}

/** Часть сообщения, которую Fluxer сливает в известное: закреп меняет только `pinned`. */
export interface MessagePinnedData {
	readonly id: string;
	readonly channel_id: string;
	readonly guild_id?: string;
	readonly pinned: boolean;
}

/** Участники ветки изменились (Р360) — `THREAD_MEMBERS_UPDATE` Fluxer. */
export interface ThreadMembersUpdateData {
	readonly id: string;
	readonly guild_id: string;
	readonly member_count: number;
	readonly added_members?: ReadonlyArray<Omit<ThreadMemberResponse, 'member'> & {readonly member?: GuildMemberData}>;
	readonly removed_member_ids?: ReadonlyArray<string>;
}

export interface GuildMembersChunkData {
	readonly guild_id: string;
	readonly members: ReadonlyArray<GuildMemberData>;
	readonly chunk_index: number;
	readonly chunk_count: number;
	readonly presences?: ReadonlyArray<PresenceRecord>;
	readonly nonce?: string;
}

/** Событие шлюза Fluxer и форма его данных. */
interface DispatchDataMap {
	READY: ReadyPayload;
	RESUMED: Record<string, never>;
	GUILD_CREATE: GuildReadyData;
	GUILD_UPDATE: WireGuild;
	GUILD_DELETE: GuildDeletePayload;
	GUILD_ROLE_CREATE: GuildRoleCreatePayload;
	GUILD_ROLE_UPDATE: GuildRoleUpdatePayload;
	GUILD_ROLE_DELETE: GuildRoleDeletePayload;
	GUILD_EMOJIS_UPDATE: GuildEmojisUpdatePayload;
	GUILD_STICKERS_UPDATE: GuildStickersUpdatePayload;
	GUILD_MEMBER_ADD: GuildMemberAddPayload;
	GUILD_MEMBER_UPDATE: GuildMemberUpdatePayload;
	GUILD_MEMBER_REMOVE: GuildMemberRemovePayload;
	GUILD_MEMBERS_CHUNK: GuildMembersChunkData;
	GUILD_MEMBER_LIST_UPDATE: GuildMemberListUpdatePayload;
	GUILD_COUNTS_UPDATE: GuildCountsUpdatePayload;
	CHANNEL_CREATE: WireChannel;
	CHANNEL_UPDATE: ChannelUpdatePayload;
	CHANNEL_DELETE: ChannelDeletePayload;
	MESSAGE_CREATE: WireMessage;
	MESSAGE_UPDATE: WireMessage | MessagePinnedData;
	MESSAGE_DELETE: MessageDeleteData;
	MESSAGE_DELETE_BULK: MessageDeleteBulkData;
	INBOX_CHANGED: {bookmarks: boolean; dismissed: Array<string>};
	MESSAGE_ACK: MessageAckPayload;
	MESSAGE_REACTION_ADD: MessageReactionData;
	MESSAGE_REACTION_REMOVE: MessageReactionData;
	MESSAGE_REACTION_REMOVE_EMOJI: MessageReactionRemoveEmojiData;
	MESSAGE_REACTION_REMOVE_ALL: MessageReactionRemoveAllData;
	CHANNEL_PINS_UPDATE: ChannelPinsUpdatePayload;
	ENTRANCE_SOUND_PLAY: EntranceSoundPlayPayload;
	USER_CONNECTIONS_UPDATE: {connections: ConnectionListResponse};
	SAVED_MEDIA_CHANGED: Record<string, never>;
	ENTRANCE_SOUNDS_CHANGED: Record<string, never>;
	PROFILE_INVALIDATED: {user_id: string};
	INSTANCE_BADGES_CHANGED: Record<string, never>;
	USER_NOTE_UPDATE: UserNoteUpdatePayload;
	USER_UPDATE: UserUpdatePayload;
	/** Свои ключи доступа (Ш5.5) — список целиком. */
	WEBAUTHN_CREDENTIALS_UPDATE: ReadonlyArray<WebAuthnCredential>;
	USER_PINNED_DMS_UPDATE: ReadonlyArray<string>;
	USER_SETTINGS_UPDATE: UserSettingsResponse;
	USER_GUILD_SETTINGS_UPDATE: GatewayGuildSettings;
	RELATIONSHIP_ADD: RelationshipWire;
	RELATIONSHIP_UPDATE: RelationshipWire;
	RELATIONSHIP_REMOVE: {readonly id: string};
	PRESENCE_UPDATE: PresenceRecord;
	TYPING_START: TypingStartData;
	// Голос (Ш7).
	VOICE_STATE_UPDATE: VoiceState;
	VOICE_SERVER_UPDATE: VoiceServerUpdateData;
	// Звонки в личных каналах (Р283).
	CALL_CREATE: GatewayCallData;
	CALL_UPDATE: GatewayCallData;
	CALL_DELETE: {readonly channel_id: string};
	// Ветки (Р360).
	FORUM_UNREADS: ForumUnreadsPayload;
	THREAD_CREATE: ChannelWire;
	THREAD_UPDATE: ChannelWire;
	THREAD_DELETE: ThreadDeletePayload;
	THREAD_LIST_SYNC: ThreadListSyncPayload;
	THREAD_MEMBER_UPDATE: ThreadMemberResponse & {guild_id: string};
	THREAD_MEMBERS_UPDATE: ThreadMembersUpdateData;
	THREAD_MEMBER_LIST_UPDATE: ThreadMemberListPayload;
}

/**
 * Куда и с чем подключиться к LiveKit — только сессии, которая просила войти. Звонок в личном канале —
 * без `guild_id`, как у сервера Fluxer: строку "0" клиент отбросил бы.
 */
export interface VoiceServerUpdateData {
	readonly token: string;
	readonly endpoint: string;
	readonly connection_id: string;
	readonly guild_id?: string;
	readonly channel_id: string;
	/**
	 * Зашифрованный звонок (Ш7д): метка `CALL_E2EE_MARKER` — по ней Fluxer подключает комнату с воркером
	 * шифрования; ключи воркер берёт из журнала звонка, а не отсюда.
	 */
	readonly e2ee_key: string | null;
}

export type DispatchType = keyof DispatchDataMap;

/** Событие для Fluxer: только JSON (id — десятичные строки, время — ISO), без bigint. */
export type Dispatch = {
	readonly [Type in DispatchType]: {readonly type: Type; readonly data: DispatchDataMap[Type]};
}[DispatchType];

export const dispatch = <Type extends DispatchType>(type: Type, data: DispatchDataMap[Type]): Dispatch =>
	({type, data}) as Dispatch;

/** Запрос участников этого соединения: nonce Fluxer и номер следующего куска ответа. */
export interface MemberRequest {
	readonly nonce: string | undefined;
	readonly chunkIndex: number;
	/** Сколько запросов ядру ещё не ответили до конца: запрос Fluxer по id делится по 100. */
	readonly openParts: number;
}

/**
 * Что переводчику нужно знать сверх кадра — прошлые кадры сессии (их помнит `SessionMirror`).
 * Переводчик видит состояние до кадра: канал, который кадр удаляет, ещё на месте.
 */
export interface TranslateContext {
	isFriend(userId: bigint): boolean;
	/** Свой id — из `Synced`. */
	readonly selfId: bigint;
	/** Время приёма кадра: у части событий Fluxer есть отметка, которой в кадре нет. */
	readonly nowMs: number;
	/** Язык интерфейса на устройстве: им Fluxer получает настройки, где язык не выбран. */
	readonly deviceLocale: string;
	user(userId: bigint): User | undefined;
	/** Гильдия сессии — из `Synced` и событий. */
	guild(guildId: bigint): Guild | undefined;
	/** Участник, которого сессия видела: свой — из `Synced`, другие — из кусков участников и событий. */
	member(guildId: bigint, userId: bigint): Member | undefined;
	/** Гильдии, где сессия видела пользователя участником; все они — свои. */
	memberGuildIds(userId: bigint): ReadonlyArray<bigint>;
	channel(channelId: bigint): Channel | undefined;
	/** Ветка, которую сессия видела (Р360): из снимков, событий и ответов команд. */
	thread(threadId: bigint): Thread | undefined;
	/** Каналы категории. */
	children(categoryId: bigint): ReadonlyArray<Channel>;
	/** Настройки уведомлений гильдии: строка гильдии и строки её каналов. */
	notifications(guildId: bigint): ReadonlyArray<NotificationSettings>;
	memberRequest(nonce: bigint): MemberRequest | undefined;
	/** Nonce Fluxer по nonce ядра у своего сообщения; чужой (другое устройство) — undefined. */
	fluxerNonce(nonce: bigint): string | undefined;
	/** Последние счётчики гильдии: `GuildUpdated` их не несёт, а Fluxer заменяет гильдию целиком. */
	guildCounts(guildId: bigint): GuildCounts | undefined;
	/** Адрес вложения в Kitsunebi с билетом сессии (Ш6а); узла нет — null. */
	attachmentUrl(guildId: bigint, channelId: bigint, hex: string): string | null;
	/** Личный канал сессии — с `can_send` (Р285); не личный или неизвестный — undefined. */
	directChannel(channelId: bigint): DirectChannel | undefined;
}

export interface GuildCounts {
	readonly memberCount: number;
	readonly onlineCount: number;
}
