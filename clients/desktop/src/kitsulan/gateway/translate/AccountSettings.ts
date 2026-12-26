// SPDX-License-Identifier: AGPL-3.0-or-later
// Настройки аккаунта: `UserSettings` ядра → настройки учётной записи Fluxer (READY, событие, ответ
// моста). Пары перечислений — в обе стороны: обратно их берёт `rest/SettingsRoutes.ts`.

import {normalizeLocale} from '@app/app/I18n';
import {PRIVACY_SETUP_VERSION} from '@app/features/user/constants/PrivacySetupConstants';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {fluxerCustomStatus} from '@app/kitsulan/gateway/translate/CustomStatus';
import {id} from '@app/kitsulan/rest/Convert';
import {base64Encode} from '@bufbuild/protobuf/wire';
import {type StatusType, StatusTypes} from '@fluxer/constants/src/StatusConstants';
import {
	DEFAULT_GUILD_FOLDER_ICON,
	FriendSourceFlags,
	GroupDmAddPermissionFlags,
	GuildFolderFlags,
	type GuildFolderIcon,
	GuildFolderIcons,
	IncomingCallFlags,
	ProfilePrivacyLevels,
	RenderSpoilers,
	type RenderSpoilersValue,
	SensitiveMediaFilterLevel,
	type SensitiveMediaFilterLevelValue,
	type StickerAnimationOption,
	StickerAnimationOptions,
	ThemeTypes,
	type TimeFormatType,
	TimeFormatTypes,
	type TimestampFormatType,
	TimestampFormatTypes,
	UNCATEGORIZED_FOLDER_ID,
} from '@fluxer/constants/src/UserConstants';
import type {UserSettingsResponse} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import {
	DmMediaFilter,
	type GuildFolder,
	NsfwDisplay,
	SpoilerReveal,
	StatusChoice,
	StickerAnimation,
	TimeFormat,
	TimestampFormat,
	type UserSettings,
} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

/** Значение ядра и значение Fluxer. */
export type Pairs<Core, Fluxer> = ReadonlyArray<readonly [Core, Fluxer]>;

export const STATUSES: Pairs<StatusChoice, StatusType> = [
	[StatusChoice.ONLINE, StatusTypes.ONLINE],
	[StatusChoice.IDLE, StatusTypes.IDLE],
	[StatusChoice.DO_NOT_DISTURB, StatusTypes.DND],
	[StatusChoice.INVISIBLE, StatusTypes.INVISIBLE],
];

export const TIME_FORMATS: Pairs<TimeFormat, TimeFormatType> = [
	[TimeFormat.UNSPECIFIED, TimeFormatTypes.AUTO],
	[TimeFormat.TWELVE_HOUR, TimeFormatTypes.TWELVE_HOUR],
	[TimeFormat.TWENTY_FOUR_HOUR, TimeFormatTypes.TWENTY_FOUR_HOUR],
];

export const TIMESTAMP_FORMATS: Pairs<TimestampFormat, TimestampFormatType> = [
	[TimestampFormat.UNSPECIFIED, TimestampFormatTypes.AUTO],
	[TimestampFormat.ISO_8601, TimestampFormatTypes.ISO_8601],
	[TimestampFormat.DAY_MONTH_YEAR, TimestampFormatTypes.DAY_MONTH_YEAR],
	[TimestampFormat.MONTH_DAY_YEAR, TimestampFormatTypes.MONTH_DAY_YEAR],
];

export const STICKER_ANIMATIONS: Pairs<StickerAnimation, StickerAnimationOption> = [
	[StickerAnimation.ALWAYS, StickerAnimationOptions.ALWAYS_ANIMATE],
	[StickerAnimation.ON_INTERACTION, StickerAnimationOptions.ANIMATE_ON_INTERACTION],
	[StickerAnimation.NEVER, StickerAnimationOptions.NEVER_ANIMATE],
];

export const SPOILER_REVEALS: Pairs<SpoilerReveal, RenderSpoilersValue> = [
	[SpoilerReveal.ALWAYS, RenderSpoilers.ALWAYS],
	[SpoilerReveal.ON_CLICK, RenderSpoilers.ON_CLICK],
	[SpoilerReveal.IF_MODERATOR, RenderSpoilers.IF_MODERATOR],
];

export const DM_MEDIA_FILTERS: Pairs<DmMediaFilter, SensitiveMediaFilterLevelValue> = [
	[DmMediaFilter.SHOW, SensitiveMediaFilterLevel.SHOW],
	[DmMediaFilter.BLUR, SensitiveMediaFilterLevel.BLUR],
	[DmMediaFilter.BLOCK, SensitiveMediaFilterLevel.BLOCK],
];

/**
 * Показ каналов NSFW (Р41) — в фильтре Fluxer для сообществ (Р82): показать, предупредить (у Fluxer —
 * «размыть», то есть предупреждение перед каналом), скрыть. Не задано — как WARN.
 */
export const NSFW_DISPLAYS: Pairs<NsfwDisplay, SensitiveMediaFilterLevelValue> = [
	[NsfwDisplay.SHOW, SensitiveMediaFilterLevel.SHOW],
	[NsfwDisplay.WARN, SensitiveMediaFilterLevel.BLUR],
	[NsfwDisplay.HIDE, SensitiveMediaFilterLevel.BLOCK],
];

/** Значение Fluxer для значения ядра; не задано или без пары — `fallback`. */
function fluxerOf<Core, Fluxer, Fallback>(
	pairs: Pairs<Core, Fluxer>,
	value: Core | undefined,
	fallback: Fallback,
): Fluxer | Fallback {
	const pair = value === undefined ? undefined : pairs.find(([core]) => core === value);
	return pair !== undefined ? pair[1] : fallback;
}

/** Значение ядра для значения Fluxer; без пары — undefined. */
export function coreOf<Core, Fluxer>(pairs: Pairs<Core, Fluxer>, value: unknown): Core | undefined {
	return pairs.find(([, fluxer]) => fluxer === value)?.[0];
}

const FOLDER_ICONS = new Set<string>(Object.values(GuildFolderIcons));

function folder(source: GuildFolder): UserSettingsResponse['guild_folders'][number] {
	return {
		id: source.folderId,
		name: source.name || null,
		color: source.color ?? null,
		flags: source.iconWhenCollapsed ? GuildFolderFlags.SHOW_ICON_WHEN_COLLAPSED : 0,
		icon: FOLDER_ICONS.has(source.icon) ? (source.icon as GuildFolderIcon) : DEFAULT_GUILD_FOLDER_ICON,
		guild_ids: source.guildIds.map(id),
	};
}

/** Папки новой учётной записи Fluxer: одна «вне папок», пустая. */
const defaultFolders = (): UserSettingsResponse['guild_folders'] => [
	{
		id: UNCATEGORIZED_FOLDER_ID,
		name: null,
		color: null,
		flags: 0,
		icon: DEFAULT_GUILD_FOLDER_ICON,
		guild_ids: [],
	},
];

/**
 * Настройки Fluxer из настроек ядра. Не заданное у ядра — умолчание Fluxer для новой учётной записи
 * (`UserSettings.getDefaultUserSettings` его сервера, вариант для взрослого: возраста у KitsuLAN
 * нет); язык — тот, что уже на устройстве (`deviceLocale`), иначе READY переключил бы интерфейс.
 * Для отсутствующих в ядре полей (отдельные настройки звонков)
 * Fluxer получает тоже умолчания; фильтр для сообществ — показ каналов NSFW (Р82). Статус-текст —
 * пока не погас (Р293).
 * Мастер приватности считается пройденным: его настроек у KitsuLAN нет.
 */
export function accountSettings(s: UserSettings | undefined, deviceLocale: string): UserSettingsResponse {
	return {
		status: fluxerOf(STATUSES, s?.status, StatusTypes.ONLINE),
		status_resets_at: s?.statusResetsAtMs ? isoFromMs(s.statusResetsAtMs) : null,
		status_resets_to: fluxerOf(STATUSES, s?.statusResetsTo, null),
		theme: s?.theme || ThemeTypes.DARK,
		locale: normalizeLocale(s?.locale || deviceLocale),
		regional_format: s?.regionalFormat || null,
		restricted_guilds: s?.restrictedGuilds?.guildIds.map(id) ?? [],
		bot_restricted_guilds: s?.botRestrictedGuilds?.guildIds.map(id) ?? [],
		default_guilds_restricted: s?.defaultGuildsRestricted ?? false,
		bot_default_guilds_restricted: s?.botDefaultGuildsRestricted ?? false,
		inline_attachment_media: s?.inlineAttachmentMedia ?? true,
		inline_embed_media: s?.inlineEmbedMedia ?? true,
		gif_auto_play: s?.gifAutoPlay ?? true,
		render_embeds: s?.renderEmbeds ?? true,
		render_reactions: s?.renderReactions ?? true,
		animate_emoji: s?.animateEmoji ?? true,
		animate_stickers: fluxerOf(STICKER_ANIMATIONS, s?.animateStickers, StickerAnimationOptions.ALWAYS_ANIMATE),
		render_spoilers: fluxerOf(SPOILER_REVEALS, s?.renderSpoilers, RenderSpoilers.ON_CLICK),
		message_display_compact: s?.messageDisplayCompact ?? false,
		friend_source_flags:
			s?.friendSourceFlags ?? (FriendSourceFlags.MUTUAL_FRIENDS | FriendSourceFlags.MUTUAL_GUILDS),
		incoming_call_flags: s?.incomingCallFlags ?? IncomingCallFlags.GUILD_MEMBERS,
		group_dm_add_permission_flags: s?.groupDmAddPermissionFlags ?? GroupDmAddPermissionFlags.FRIENDS_ONLY,
		guild_folders: s?.guildFolders !== undefined ? s.guildFolders.folders.map(folder) : defaultFolders(),
		custom_status: fluxerCustomStatus(s?.customStatus),
		afk_timeout: s?.afkTimeoutMs ? Math.round(s.afkTimeoutMs / 1000) : 600,
		time_format: fluxerOf(TIME_FORMATS, s?.timeFormat, TimeFormatTypes.AUTO),
		timestamp_format: fluxerOf(TIMESTAMP_FORMATS, s?.timestampFormat, TimestampFormatTypes.AUTO),
		developer_mode: s?.developerMode ?? false,
		trusted_domains: s?.trustedDomains?.domains ?? [],
		default_hide_muted_channels: s?.defaultHideMutedChannels ?? false,
		sensitive_content_friend_dm_filter: fluxerOf(DM_MEDIA_FILTERS, s?.friendDmFilter, SensitiveMediaFilterLevel.SHOW),
		sensitive_content_non_friend_dm_filter: fluxerOf(DM_MEDIA_FILTERS, s?.nonFriendDmFilter, SensitiveMediaFilterLevel.BLOCK),
		// У Fluxer для сообществ — только «показать» и «размыть»; третье значение («скрыть») его
		// хранилище держит как число и без схемы (Р82).
		sensitive_content_guild_filter: fluxerOf(
			NSFW_DISPLAYS,
			s?.nsfwDisplay,
			SensitiveMediaFilterLevel.BLUR,
		) as UserSettingsResponse['sensitive_content_guild_filter'],
		allow_mature_content_on_ios: false,
		suppress_unprivileged_self_mentions: false,
		suppress_unprivileged_self_mentions_bypass_user_ids: [],
		staff_dm_access_user_ids: [],
		synced_preferences: s?.clientPreferences?.length ? base64Encode(s.clientPreferences) : '',
		profile_privacy:
			s?.profilePrivacy === ProfilePrivacyLevels.ALL_GUILDS || s?.profilePrivacy === ProfilePrivacyLevels.FRIENDS_ONLY
				? s.profilePrivacy
				: ProfilePrivacyLevels.SMALL_GUILDS_ONLY,
		default_share_voice_activity: s?.defaultShareVoiceActivity ?? true,
		privacy_setup_version: PRIVACY_SETUP_VERSION,
		privacy_setup_completed_at: null,
	};
}
