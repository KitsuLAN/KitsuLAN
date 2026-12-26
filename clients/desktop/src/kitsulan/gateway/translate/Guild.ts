// SPDX-License-Identifier: AGPL-3.0-or-later
// Гильдии, каналы, роли, участники, личные каналы.

import type {GuildReadyData} from '@app/features/gateway/types/GatewayGuildTypes';
import type {VoiceState as WireVoiceState} from '@app/features/gateway/types/GatewayVoiceTypes';
import {getStreamKey} from '@app/features/voice/components/StreamKeys';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {currentMaxVoiceBitrate} from '@app/kitsulan/instance/InstanceVoice';
import {threadChannel} from '@app/kitsulan/gateway/translate/Thread';
import {idOrNull, isoFromMs, permissions} from '@app/kitsulan/gateway/translate/Common';
import {userCard} from '@app/kitsulan/gateway/translate/User';
import {hex, id} from '@app/kitsulan/rest/Convert';
import {ChannelOverwriteTypes, ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {
	ContentWarningLevel,
	GuildFeatures,
	GuildMFALevel,
	GuildNSFWLevel,
	GuildOperations,
	GuildSplashCardAlignment,
	type GuildSplashCardAlignmentValue,
	GuildVerificationLevel,
	type GuildVerificationLevelValue,
	SystemChannelFlags,
} from '@fluxer/constants/src/GuildConstants';
import {ChannelFlags} from '@fluxer/constants/src/ThreadConstants';
import {MessageNotifications} from '@fluxer/constants/src/NotificationConstants';
import type {ChannelOverwrite, Channel as WireChannel} from '@fluxer/schema/src/domains/channel/ChannelSchemas';
import type {
	GuildEmoji as WireGuildEmoji,
	GuildSticker as WireGuildSticker,
} from '@fluxer/schema/src/domains/guild/GuildEmojiSchemas';
import type {GuildMemberData} from '@fluxer/schema/src/domains/guild/GuildMemberSchemas';
import type {Guild as WireGuild} from '@fluxer/schema/src/domains/guild/GuildResponseSchemas';
import type {GuildRole} from '@fluxer/schema/src/domains/guild/GuildRoleSchemas';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {DirectChannel, DirectGroup} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import type {GuildSnapshot, VoiceState} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {
	type Channel,
	ChannelKind,
	type ForumEmoji,
	type ForumSettings,
	type Guild,
	type GuildEmoji,
	type GuildSticker,
	type Member,
	OverwriteTarget,
	type PermissionOverwrite,
	type Role,
	SplashCardAlignment,
	VerificationLevel,
} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {ChannelState} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import {NotificationLevel} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

/** Функции битрейта голоса Fluxer по пределу инстанса (Р261). */
function bitrateFeatures(): Array<string> {
	const max = currentMaxVoiceBitrate();
	if (max >= 384_000) return [GuildFeatures.AUDIO_BITRATE_384_KBPS];
	if (max >= 256_000) return [GuildFeatures.AUDIO_BITRATE_256_KBPS];
	if (max >= 128_000) return [GuildFeatures.AUDIO_BITRATE_128_KBPS];
	return [];
}

const imageHash = (bytes: Uint8Array): string | null => (bytes.length > 0 ? hex(bytes) : null);
const imageSize = (value: number): number | null => (value > 0 ? value : null);

/** Выравнивание карточки на заставке: ядро → Fluxer. */
const SPLASH_ALIGNMENTS: Readonly<Record<SplashCardAlignment, GuildSplashCardAlignmentValue>> = {
	[SplashCardAlignment.UNSPECIFIED]: GuildSplashCardAlignment.CENTER,
	[SplashCardAlignment.CENTER]: GuildSplashCardAlignment.CENTER,
	[SplashCardAlignment.LEFT]: GuildSplashCardAlignment.LEFT,
	[SplashCardAlignment.RIGHT]: GuildSplashCardAlignment.RIGHT,
};

/** Уровень проверки (паритет 2.3, Р364): ядро → Fluxer. */
const VERIFICATION_LEVELS: Readonly<Record<VerificationLevel, GuildVerificationLevelValue>> = {
	[VerificationLevel.UNSPECIFIED]: GuildVerificationLevel.NONE,
	[VerificationLevel.NONE]: GuildVerificationLevel.NONE,
	[VerificationLevel.LOW]: GuildVerificationLevel.LOW,
	[VerificationLevel.MEDIUM]: GuildVerificationLevel.MEDIUM,
	[VerificationLevel.HIGH]: GuildVerificationLevel.HIGH,
};

/**
 * Гильдия без ролей. Картинки — значок (Р282), баннер, заставка и фон карточки приглашения (Р289): hex
 * BLAKE3 в Kitsunebi (`kitsulan:instance`), адрес собирает `ProfileImages`; нет — `null`, у значка это
 * заглушка Fluxer с буквами. Баннер и заставку Fluxer показывает с функциями `BANNER` и `INVITE_SPLASH`:
 * у KitsuLAN они у каждого сообщества.
 */
export function guildProperties(guild: Guild): Omit<WireGuild, 'roles'> {
	return {
		id: id(guild.guildId),
		name: guild.name,
		icon: imageHash(guild.iconBlake3),
		banner: imageHash(guild.bannerBlake3),
		banner_width: imageSize(guild.bannerWidth),
		banner_height: imageSize(guild.bannerHeight),
		splash: imageHash(guild.splashBlake3),
		splash_width: imageSize(guild.splashWidth),
		splash_height: imageSize(guild.splashHeight),
		splash_card_alignment: SPLASH_ALIGNMENTS[guild.splashCardAlignment] ?? GuildSplashCardAlignment.CENTER,
		embed_splash: imageHash(guild.embedSplashBlake3),
		embed_splash_width: imageSize(guild.embedSplashWidth),
		embed_splash_height: imageSize(guild.embedSplashHeight),
		// Fluxer отличает гильдию по этому ключу (`Guild.isGuildInput`): он нужен и пустым. Свой адрес (Р364).
		vanity_url_code: guild.vanityCode || null,
		owner_id: id(guild.ownerId),
		message_history_cutoff: guild.messageHistoryCutoffMs > 0n ? new Date(Number(guild.messageHistoryCutoffMs)).toISOString() : null,
		// Системный и AFK-канал (паритет 2.3, Р364). В AFK-канал клиент Fluxer переносит себя сам.
		system_channel_id: idOrNull(guild.systemChannelId),
		system_channel_flags: guild.suppressJoinNotices ? SystemChannelFlags.SUPPRESS_JOIN_NOTIFICATIONS : 0,
		afk_channel_id: idOrNull(guild.afkChannelId),
		afk_timeout: guild.afkTimeoutS,
		explicit_content_filter: guild.explicitContentFilter,
		verification_level: VERIFICATION_LEVELS[guild.verificationLevel] ?? GuildVerificationLevel.NONE,
		// Второй фактор от модераторов (Р364).
		mfa_level: guild.secondFactorRequired ? GuildMFALevel.ELEVATED : GuildMFALevel.NONE,
		// 18+ у всего сообщества и предупреждение о содержимом (Р364).
		nsfw: guild.nsfw,
		nsfw_level: guild.nsfw ? GuildNSFWLevel.AGE_RESTRICTED : GuildNSFWLevel.SAFE,
		content_warning_level: guild.contentWarning ? ContentWarningLevel.CONTENT_WARNING : ContentWarningLevel.INHERIT,
		content_warning_text: guild.contentWarningText || null,
		// Пауза инвайтов (Р44) — у Fluxer и функция гильдии, и выключенная операция; предел битрейта
		// голоса — тоже функция гильдии у Fluxer, у KitsuLAN он от инстанса (Р261, Д8).
		features: [
			...(guild.mediaFilterMode === 'off' ? [GuildFeatures.MEDIA_FILTER_OFF] : []),
			...(guild.mediaFilterMode === 'strict' ? [GuildFeatures.MEDIA_FILTER_STRICT] : []),
			...(guild.mediaFilterRequired ? [GuildFeatures.MEDIA_FILTER_REQUIRED] : []),
			...(guild.visitsEnabled ? [GuildFeatures.VISITS_ENABLED] : []),
			...(guild.invitesPaused ? [GuildFeatures.INVITES_DISABLED] : []),
			GuildFeatures.STAGE_CHANNELS,
			GuildFeatures.BANNER,
			GuildFeatures.INVITE_SPLASH,
			...(guild.detachedBanner ? [GuildFeatures.DETACHED_BANNER] : []),
			...(guild.hideOwnerCrown ? [GuildFeatures.HIDE_OWNER_CROWN] : []),
			...(guild.flexibleChannelNames ? [GuildFeatures.TEXT_CHANNEL_FLEXIBLE_NAMES] : []),
			...(guild.allowEmojiCloning ? [GuildFeatures.CLONE_EMOJI_ENABLED] : []),
			...(guild.allowStickerCloning ? [GuildFeatures.CLONE_STICKER_ENABLED] : []),
			...(guild.memberDmsDisabled ? [GuildFeatures.MEMBER_DMS_DISABLED] : []),
			// Свой адрес — у каждого сообщества (Р364): Fluxer по функции показывает вкладку.
			GuildFeatures.VANITY_URL,
			...bitrateFeatures(),
		],
		default_message_notifications:
			guild.defaultNotificationLevel === NotificationLevel.NONE
				? MessageNotifications.NO_MESSAGES
				: guild.defaultNotificationLevel === NotificationLevel.MENTIONS
					? MessageNotifications.ONLY_MENTIONS
					: MessageNotifications.ALL_MESSAGES,
		// Пауза инвайтов (Р44) — выключенные инвайты Fluxer.
		disabled_operations: guild.invitesPaused ? GuildOperations.INSTANT_INVITES : 0,
	};
}

const CHANNEL_TYPES: Readonly<Record<ChannelKind, number>> = {
	[ChannelKind.UNSPECIFIED]: ChannelTypes.GUILD_TEXT,
	[ChannelKind.TEXT]: ChannelTypes.GUILD_TEXT,
	[ChannelKind.BROADCAST]: ChannelTypes.GUILD_STAGE_VOICE,
	[ChannelKind.STAGE]: ChannelTypes.GUILD_STAGE_VOICE,
	[ChannelKind.VOICE]: ChannelTypes.GUILD_VOICE,
	[ChannelKind.CATEGORY]: ChannelTypes.GUILD_CATEGORY,
	[ChannelKind.RELEASES]: ChannelTypes.GUILD_RELEASES,
	// Новостной канал (Р359) — новости Fluxer.
	[ChannelKind.NEWS]: ChannelTypes.GUILD_ANNOUNCEMENT,
	[ChannelKind.FORUM]: ChannelTypes.GUILD_FORUM,
	[ChannelKind.MEDIA]: ChannelTypes.GUILD_MEDIA,
	[ChannelKind.LINK]: ChannelTypes.GUILD_LINK,
};

export const channelType = (kind: ChannelKind): number => CHANNEL_TYPES[kind] ?? ChannelTypes.GUILD_TEXT;

function forumEmoji(emoji?: ForumEmoji) {
	return {emoji_id: idOrNull(emoji?.emojiId ?? 0n), emoji_name: emoji?.emojiName || null};
}

function forumFields(settings: ForumSettings) {
	const tags = settings.tagChange.case === 'availableTags' ? settings.tagChange.value.tags : [];
	return {
		available_tags: tags.map((tag) => ({
			id: id(tag.id),
			name: tag.name,
			moderated: tag.moderated,
			...forumEmoji(tag.emoji),
		})),
		default_reaction_emoji: settings.defaultReaction ? forumEmoji(settings.defaultReaction) : null,
		default_forum_layout: settings.layout ?? 0,
		default_sort_order: settings.sort ?? 0,
		default_tag_setting: settings.matchAll ? ('match_all' as const) : ('match_some' as const),
		flags:
			(settings.requireTag ? ChannelFlags.REQUIRE_TAG : 0) |
			(settings.hideDownloads ? ChannelFlags.HIDE_MEDIA_DOWNLOAD_OPTIONS : 0),
	};
}

function overwrite(source: PermissionOverwrite): ChannelOverwrite {
	return {
		id: id(source.targetId),
		type: source.target === OverwriteTarget.MEMBER ? ChannelOverwriteTypes.MEMBER : ChannelOverwriteTypes.ROLE,
		allow: permissions(source.allow),
		deny: permissions(source.deny),
	};
}

/**
 * Канал гильдии. Канал без своих переопределений наследует переопределения категории (Р34);
 * у Fluxer наследования нет — переопределения категории кладутся в канал.
 */
export function guildChannel(
	channel: Channel,
	parent: Channel | undefined,
	state: ChannelState | undefined,
): WireChannel {
	const inherited = channel.overwrites.length === 0 && parent !== undefined ? parent.overwrites : channel.overwrites;
	return {
		id: id(channel.channelId),
		guild_id: id(channel.guildId),
		type: channelType(channel.kind),
		...(channel.kind === ChannelKind.BROADCAST && {kitsulan_broadcast: true}),
		...(channel.forum?.feedback && {kitsulan_feedback: true}),
		name: channel.name,
		topic: channel.topic || null,
		...(channel.kind === ChannelKind.LINK && {url: channel.url}),
		position: channel.position,
		parent_id: idOrNull(channel.parentId),
		permission_overwrites: inherited.map(overwrite),
		// 18+ — отметка самого канала или всего сообщества (Р364), от категории не наследуется (Р41). Неотмеченный
		// канал и категория у Fluxer «наследуют» — он смотрит на сообщество.
		nsfw: channel.nsfw,
		nsfw_override: channel.nsfw ? true : null,
		// Своё предупреждение канала; нет — «наследовать», как у сообщества.
		content_warning_level: channel.contentWarning ? ContentWarningLevel.CONTENT_WARNING : ContentWarningLevel.INHERIT,
		content_warning_text: channel.contentWarningText || null,
		rate_limit_per_user: Math.ceil(channel.slowmodeMs / 1000),
		// Голосовой канал (Ш7, Р261): предел участников и битрейт — потолок микрофона (Р263); регион —
		// узел звонков (Р341), `null` — «Автоматически»; предел подключений одного человека (Р369), у ядра
		// до Р369 его нет — умолчание Fluxer.
		...((channel.kind === ChannelKind.VOICE || channel.kind === ChannelKind.STAGE || channel.kind === ChannelKind.BROADCAST) && {
			bitrate: channel.bitrate,
			user_limit: channel.userLimit,
			rtc_region: idOrNull(channel.voiceNode),
			voice_connection_limit: channel.voiceConnectionLimit || null,
		}),
		...(state !== undefined && {last_message_id: idOrNull(state.lastMessageId)}),
		...(channel.forum && forumFields(channel.forum)),
		...((channel.kind === ChannelKind.TEXT || channel.kind === ChannelKind.NEWS || channel.forum) && {
			default_auto_archive_duration: channel.defaultAutoArchiveMinutes || null,
			default_thread_rate_limit_per_user: Math.ceil(channel.defaultThreadSlowmodeMs / 1000),
		}),
	};
}

/** Каналы снимка гильдии: родитель для наследования ищется среди них же. */
export function guildChannels(
	channels: ReadonlyArray<Channel>,
	states: ReadonlyArray<ChannelState>,
): Array<WireChannel> {
	const byId = new Map(channels.map((channel) => [channel.channelId, channel]));
	const stateById = new Map(states.map((state) => [state.channelId, state]));
	return channels.map((channel) =>
		guildChannel(channel, byId.get(channel.parentId), stateById.get(channel.channelId)),
	);
}

export function directGroup(group: DirectGroup, self: bigint, state?: ChannelState): WireChannel {
	return {
		id: id(group.channelId),
		...(state !== undefined && {last_message_id: idOrNull(state.lastMessageId)}),
		type: ChannelTypes.GROUP_DM,
		owner_id: id(group.ownerId),
		name: group.name || null,
		group_full_history: group.fullHistory,
		icon: group.iconWebp.length ? `data:image/webp;base64,${btoa(String.fromCharCode(...group.iconWebp))}` : null,
		recipients: group.members.filter((member) => member.userId !== self).map(userCard),
	};
}

/** Личный канал — DM Fluxer с одним собеседником. `can_send` у Fluxer положить некуда. */
export function directChannel(channel: DirectChannel, peer: UserPartial, state: ChannelState | undefined): WireChannel {
	return {
		id: id(channel.channelId),
		...(channel.channelId === channel.peerId
			? {type: ChannelTypes.DM_PERSONAL_NOTES}
			: {type: ChannelTypes.DM, recipients: [peer]}),
		...(state !== undefined && {last_message_id: idOrNull(state.lastMessageId)}),
	};
}

export function role(source: Role): GuildRole {
	return {
		id: id(source.roleId),
		bot_id: idOrNull(source.botId),
		name: source.name,
		color: source.color,
		position: source.position,
		hoist_position: source.hoistPosition ?? null,
		permissions: permissions(source.permissions),
		hoist: source.hoist,
		mentionable: source.mentionable,
		// Значок (Р292): hex BLAKE3 картинки — адрес собирает `ProfileImages`; или Unicode-эмодзи.
		icon: imageHash(source.iconBlake3),
		unicode_emoji: source.unicodeEmoji !== '' ? source.unicodeEmoji : null,
	};
}

/** Участник без карточки пользователя: так его кладут в сообщение и упоминание. */
export function memberFields(member: Member): Omit<GuildMemberData, 'user'> {
	return {
		nick: member.nickname || null,
		avatar: imageHash(member.avatarBlake3),
		banner: imageHash(member.bannerBlake3),
		profile_flags: member.profileFlags,
		mention_flags: member.mentionFlags,
		roles: member.roleIds.map(id),
		joined_at: isoFromMs(member.joinedAtMs),
		// Заглушён и оглушён модератором во всём сообществе (Ш7, Р256).
		mute: member.voiceMute,
		deaf: member.voiceDeaf,
		// Тайм-аут (паритет 2.2): истёкший ядро не отдаёт.
		communication_disabled_until: member.timeoutUntilMs > 0n ? isoFromMs(member.timeoutUntilMs) : null,
	};
}

export const guildMember = (member: Member, user: UserPartial): GuildMemberData => ({...memberFields(member), user});

/**
 * Что нужно для гильдии READY Fluxer: снимок `GuildCreated` уже такой; из `Synced` его собирает
 * переводчик — структура сообщества, своё участие, счётчики и головы его каналов.
 */
export type GuildParts = Pick<
	GuildSnapshot,
	| 'guild'
	| 'channels'
	| 'roles'
	| 'emojis'
	| 'stickers'
	| 'selfMember'
	| 'memberCount'
	| 'onlineCount'
	| 'channelStates'
	| 'voiceStates'
	| 'threads'
>;

/** Стикер сообщества (Р292) — `GuildSticker` Fluxer: картинку он строит по id (`/stickers/{id}`). */
export const guildSticker = (sticker: GuildSticker): WireGuildSticker => ({
	id: id(sticker.stickerId),
	name: sticker.name,
	description: sticker.description,
	tags: [...sticker.tags],
	animated: sticker.animated,
});

/** Свой эмодзи (Р292) — `GuildEmoji` Fluxer: картинку он строит по id (`/emojis/{id}` ядра). */
export const guildEmoji = (emoji: GuildEmoji): WireGuildEmoji => ({
	id: id(emoji.emojiId),
	name: emoji.name,
	animated: emoji.animated,
});

/**
 * Голосовое состояние (Ш7, Р258) — `VoiceState` Fluxer. Участник — с карточкой: без неё Fluxer не
 * рисует человека в канале. Канал 0 — вышел. Звонок в личном канале (Р283) — без сообщества: `null`.
 */
export function voiceState(state: VoiceState): WireVoiceState {
	return {
		guild_id: idOrNull(state.guildId),
		channel_id: idOrNull(state.channelId),
		user_id: id(state.userId),
		connection_id: id(state.connectionId),
		mute: state.mute,
		deaf: state.deaf,
		self_mute: state.selfMute,
		self_deaf: state.selfDeaf,
		self_video: state.selfVideo,
		self_stream: state.selfStream,
		suppress: state.suppress,
		...(state.stageId !== undefined && {
			stage_id: state.stageId.toString(),
			stage_topic: state.stageTopic,
			request_to_speak_timestamp: state.requestToSpeakMs ? new Date(Number(state.requestToSpeakMs)).toISOString() : null,
		}),
		// Чьи показы экрана смотрит (Ш7г) — ключами стримов Fluxer: без них он перестаёт показывать
		// стрим на эхе своего состояния и не знает, кто смотрит.
		viewer_stream_keys: state.watching.map((connection) =>
			getStreamKey(idOrNull(state.guildId), idOrNull(state.channelId), id(connection)),
		),
		...(state.member !== undefined &&
			state.user !== undefined && {member: guildMember(state.member, userCard(state.user))}),
	};
}

/**
 * Гильдия снимка. Участников в снимке нет (Р21) — только свой; остальных Fluxer запросит
 * `RequestMembers`. Массивы эмодзи и стикеров нужны и пустыми: без них Fluxer считает гильдию
 * недоступной.
 */
export function guildReadyData(snapshot: GuildParts, self: User | undefined): GuildReadyData | null {
	const guild = snapshot.guild;
	if (guild === undefined) return null;
	const selfMember = snapshot.selfMember;
	return {
		id: id(guild.guildId),
		properties: guildProperties(guild),
		...(guild.visiting && {visiting: true}),
		channels: guildChannels(snapshot.channels, snapshot.channelStates),
		roles: snapshot.roles.map(role),
		emojis: snapshot.emojis.map(guildEmoji),
		stickers: snapshot.stickers.map(guildSticker),
		members: selfMember !== undefined && self !== undefined ? [guildMember(selfMember, userCard(self))] : [],
		member_count: snapshot.memberCount,
		online_count: snapshot.onlineCount,
		presences: [],
		voice_states: snapshot.voiceStates.map(voiceState),
		joined_at: selfMember !== undefined ? isoFromMs(selfMember.joinedAtMs) : null,
		// Ветки (Р360): свои активные; список и есть знак Fluxer, что у сообщества ветки есть.
		...(KitsulanCapabilities.threads ? {threads: snapshot.threads.map(threadChannel)} : {}),
	};
}
