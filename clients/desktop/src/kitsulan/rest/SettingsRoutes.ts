// SPDX-License-Identifier: AGPL-3.0-or-later
// Настройки аккаунта: `/users/@me/settings` Fluxer → `SettingsService.SetUserSettings` (шаг 5.2в).
// Поле — офлайн-действие по своему времени (docs/contracts/transport.md § 1.3); блок настроек
// клиента (`synced_preferences` Fluxer) — сравнением версии, а не по времени.

import {
	accountSettings,
	coreOf,
	DM_MEDIA_FILTERS,
	NSFW_DISPLAYS,
	type Pairs,
	SPOILER_REVEALS,
	STATUSES,
	STICKER_ANIMATIONS,
	TIME_FORMATS,
	TIMESTAMP_FORMATS,
} from '@app/kitsulan/gateway/translate/AccountSettings';
import Emoji from '@app/features/emoji/state/Emoji';
import {deviceLocale, hex, snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {mutate} from '@app/kitsulan/rest/Mutations';
import type {MessageInitShape} from '@bufbuild/protobuf';
import {base64Decode} from '@bufbuild/protobuf/wire';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {GuildFolderFlags} from '@fluxer/constants/src/UserConstants';
import {
	type CustomStatusSchema,
	type GuildFolderSchema,
	SetUserSettingsRequestSchema,
	SetUserSettingsResponseSchema,
	StatusChoice,
	type UserSettings,
	UserSettingsSchema,
} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import {sha256} from '@noble/hashes/sha2.js';

type Patch = MessageInitShape<typeof SetUserSettingsRequestSchema>;
type FolderInit = MessageInitShape<typeof GuildFolderSchema>;
type CustomStatusInit = MessageInitShape<typeof CustomStatusSchema>;
/** Значение Fluxer → значение ядра; не подходит — undefined. */
type Parse<T> = (value: unknown) => T | undefined;
/** Поле Fluxer → часть запроса ядра; значение не подходит — null. */
type Reader = (value: unknown) => Partial<Patch> | null;

const read =
	<T>(parse: Parse<T>, put: (value: T) => Partial<Patch>): Reader =>
	(value) => {
		const parsed = parse(value);
		return parsed === undefined ? null : put(parsed);
	};

const oneOf =
	<Core>(pairs: Pairs<Core, unknown>): Parse<Core> =>
	(value) =>
		coreOf(pairs, value);

/** null у Fluxer — «нет»: у ядра это нулевое значение поля. */
const orEmpty =
	<T>(parse: Parse<T>, empty: T): Parse<T> =>
	(value) =>
		value === null ? empty : parse(value);

const text: Parse<string> = (value) => (typeof value === 'string' ? value : undefined);
const audience: Parse<number> = (value) =>
	typeof value === 'number' && [1, 2, 3, 4, 8, 16].includes(value) ? value : undefined;
const incomingCalls: Parse<number> = (value) =>
	typeof value === 'number' && [33, 34, 35, 36, 40].includes(value) ? value : audience(value);
const sources: Parse<number> = (value) =>
	typeof value === 'number' && Number.isInteger(value) && value >= 0 && value <= 7 ? value : undefined;
const flag: Parse<boolean> = (value) => (typeof value === 'boolean' ? value : undefined);

const isoMs: Parse<bigint> = (value) => {
	const ms = typeof value === 'string' ? Date.parse(value) : Number.NaN;
	return Number.isNaN(ms) ? undefined : BigInt(ms);
};

/** Секунды Fluxer → миллисекунды ядра (uint32). */
const secondsAsMs: Parse<number> = (value) =>
	typeof value === 'number' && Number.isInteger(value) && value >= 0 && value * 1000 <= 0xffff_ffff
		? value * 1000
		: undefined;

const strings: Parse<Array<string>> = (value) =>
	Array.isArray(value) && value.every((item) => typeof item === 'string') ? value : undefined;

const folders: Parse<Array<FolderInit>> = (value) => {
	if (!Array.isArray(value)) return undefined;
	const result: Array<FolderInit> = [];
	for (const item of value as Array<Record<string, unknown> | null>) {
		if (typeof item?.id !== 'number' || !Array.isArray(item.guild_ids)) return undefined;
		result.push({
			folderId: item.id,
			name: typeof item.name === 'string' ? item.name : '',
			...(typeof item.color === 'number' && {color: item.color}),
			icon: typeof item.icon === 'string' ? item.icon : '',
			iconWhenCollapsed:
				typeof item.flags === 'number' && (item.flags & GuildFolderFlags.SHOW_ICON_WHEN_COLLAPSED) !== 0,
			guildIds: item.guild_ids.map(snowflake),
		});
	}
	return result;
};

/**
 * Эмодзи статус-текста → строка ядра, как у реакции: Unicode — сам эмодзи, свой — `<:name:id>`. Fluxer
 * шлёт свой эмодзи одним id: имя берётся из эмодзи, которые знает клиент; ядро всё равно сверит его
 * с сообществом (Р61).
 */
const statusEmoji = (emojiId: unknown, emojiName: unknown): string | undefined => {
	if (emojiId != null) {
		if (typeof emojiId !== 'string') return undefined;
		const emoji = Emoji.getEmojiById(emojiId);
		return emoji?.id === undefined ? undefined : `<${emoji.animated ? 'a' : ''}:${emoji.name}:${emoji.id}>`;
	}
	if (emojiName != null) return typeof emojiName === 'string' ? emojiName : undefined;
	return '';
};

/** Статус-текст Fluxer (Р293); null — убрать: у ядра это статус без текста и эмодзи. */
const customStatus: Parse<CustomStatusInit> = (value) => {
	if (value === null) return {};
	if (typeof value !== 'object') return undefined;
	const status = value as Readonly<Record<string, unknown>>;
	const text = status.text ?? '';
	const expiresAtMs = status.expires_at == null ? 0n : isoMs(status.expires_at);
	const emoji = statusEmoji(status.emoji_id, status.emoji_name);
	if (typeof text !== 'string' || expiresAtMs === undefined || emoji === undefined) return undefined;
	return {text, emoji, expiresAtMs};
};

/** Поля Fluxer, которые есть у ядра; остальных у KitsuLAN нет (отдельные настройки звонков, фильтры…). */
const FIELDS = new Map<string, Reader>([
	['status', read(oneOf(STATUSES), (status) => ({status}))],
	['status_resets_at', read(orEmpty(isoMs, 0n), (statusResetsAtMs) => ({statusResetsAtMs}))],
	[
		'status_resets_to',
		read(orEmpty(oneOf(STATUSES), StatusChoice.UNSPECIFIED), (statusResetsTo) => ({statusResetsTo})),
	],
	['locale', read(text, (locale) => ({locale}))],
	['regional_format', read(orEmpty(text, ''), (regionalFormat) => ({regionalFormat}))],
	['time_format', read(oneOf(TIME_FORMATS), (timeFormat) => ({timeFormat}))],
	['timestamp_format', read(oneOf(TIMESTAMP_FORMATS), (timestampFormat) => ({timestampFormat}))],
	['theme', read(text, (theme) => ({theme}))],
	[
		'profile_privacy',
		read(
			(value) => (value === 0 || value === 1 || value === 2 ? value : undefined),
			(profilePrivacy) => ({profilePrivacy}),
		),
	],
	['incoming_call_flags', read(incomingCalls, (incomingCallFlags) => ({incomingCallFlags}))],
	['group_dm_add_permission_flags', read(audience, (groupDmAddPermissionFlags) => ({groupDmAddPermissionFlags}))],
	['friend_source_flags', read(sources, (friendSourceFlags) => ({friendSourceFlags}))],
	['default_share_voice_activity', read(flag, (defaultShareVoiceActivity) => ({defaultShareVoiceActivity}))],
	['default_guilds_restricted', read(flag, (defaultGuildsRestricted) => ({defaultGuildsRestricted}))],
	['bot_default_guilds_restricted', read(flag, (botDefaultGuildsRestricted) => ({botDefaultGuildsRestricted}))],
	['restricted_guilds', read(strings, (ids) => ({restrictedGuilds: {guildIds: ids.map(snowflake)}}))],
	['bot_restricted_guilds', read(strings, (ids) => ({botRestrictedGuilds: {guildIds: ids.map(snowflake)}}))],
	['developer_mode', read(flag, (developerMode) => ({developerMode}))],
	['message_display_compact', read(flag, (messageDisplayCompact) => ({messageDisplayCompact}))],
	['inline_attachment_media', read(flag, (inlineAttachmentMedia) => ({inlineAttachmentMedia}))],
	['inline_embed_media', read(flag, (inlineEmbedMedia) => ({inlineEmbedMedia}))],
	['render_embeds', read(flag, (renderEmbeds) => ({renderEmbeds}))],
	['render_reactions', read(flag, (renderReactions) => ({renderReactions}))],
	['render_spoilers', read(oneOf(SPOILER_REVEALS), (renderSpoilers) => ({renderSpoilers}))],
	['gif_auto_play', read(flag, (gifAutoPlay) => ({gifAutoPlay}))],
	['animate_emoji', read(flag, (animateEmoji) => ({animateEmoji}))],
	['animate_stickers', read(oneOf(STICKER_ANIMATIONS), (animateStickers) => ({animateStickers}))],
	['default_hide_muted_channels', read(flag, (defaultHideMutedChannels) => ({defaultHideMutedChannels}))],
	['afk_timeout', read(secondsAsMs, (afkTimeoutMs) => ({afkTimeoutMs}))],
	['guild_folders', read(folders, (list) => ({guildFolders: {folders: list}}))],
	['trusted_domains', read(strings, (domains) => ({trustedDomains: {domains}}))],
	['custom_status', read(customStatus, (status) => ({customStatus: status}))],
	['sensitive_content_friend_dm_filter', read(oneOf(DM_MEDIA_FILTERS), (friendDmFilter) => ({friendDmFilter}))],
	['sensitive_content_non_friend_dm_filter', read(oneOf(DM_MEDIA_FILTERS), (nonFriendDmFilter) => ({nonFriendDmFilter}))],
	// Фильтр Fluxer для сообществ — показ каналов NSFW (Р41, Р82).
	['sensitive_content_guild_filter', read(oneOf(NSFW_DISPLAYS), (nsfwDisplay) => ({nsfwDisplay}))],
]);

const PREFERENCES = 'synced_preferences';
const PREFERENCES_BASE = 'synced_preferences_base_hash';

/** Как считает Fluxer: SHA-256 байтов блока, пустой блок — ноль байтов. */
const preferencesHash = (settings: UserSettings): string =>
	hex(sha256(settings.clientPreferences ?? new Uint8Array()));

/** Fluxer на это перечитывает настройки, сливает с ними свои и повторяет. */
const preferencesConflict = (request: BridgeRequest) =>
	fluxerError(
		request.method,
		request.path,
		409,
		APIErrorCodes.SYNCED_PREFERENCES_CONFLICT,
		'Настройки клиента уже изменены на другом устройстве',
	);

function invalidField(request: BridgeRequest, field: string) {
	const message = 'Неверное значение настройки';
	return fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, message, [
		{path: field, message},
	]);
}

/** Настройки, известные сессии: из `Synced`, событий и ответов команд. */
function knownSettings(request: BridgeRequest): UserSettings {
	const settings = requireGateway(request).userSettings();
	if (settings === undefined) {
		const code = APIErrorCodes.SERVICE_UNAVAILABLE;
		throw fluxerError(request.method, request.path, 503, code, 'Настройки аккаунта ещё не пришли');
	}
	return settings;
}

/**
 * Блок настроек клиента и версия, на которой он построен. Fluxer называет основу хешем блока,
 * который видел последним; ядро — версией. Хеш не совпал с блоком сессии — основа старая или
 * сессия ушла вперёд: конфликт сразу, Fluxer перечитает настройки. Без хеша — поверх текущих,
 * как у Fluxer.
 */
function preferences(request: BridgeRequest, body: Readonly<Record<string, unknown>>): Partial<Patch> {
	const raw = body[PREFERENCES];
	if (raw !== null && typeof raw !== 'string') throw invalidField(request, PREFERENCES);
	let bytes: Uint8Array;
	try {
		bytes = raw ? base64Decode(raw) : new Uint8Array();
	} catch {
		throw invalidField(request, PREFERENCES);
	}
	const current = knownSettings(request);
	const base = body[PREFERENCES_BASE];
	if (base !== undefined && base !== preferencesHash(current)) throw preferencesConflict(request);
	return {clientPreferences: bytes, clientPreferencesVersion: current.clientPreferencesVersion};
}

/** Конфликт версии блока: текущие настройки — в ошибке, сессия берёт их до того, как Fluxer перечитает. */
function conflictOf(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError) || error.code !== Code.Aborted) return error;
	const current = error.findDetails(UserSettingsSchema)[0];
	if (current === undefined) return error;
	request.gateway?.userSettingsObserved(current);
	return preferencesConflict(request);
}

export const SETTINGS_ROUTES: ReadonlyArray<Route> = [
	/** Fluxer перечитывает настройки после конфликта; ответ — из памяти сессии, она в курсе. */
	route('GET', '/users/@me/settings', async (request) => accountSettings(knownSettings(request), deviceLocale())),

	/**
	 * Только заданные поля, время действия — сейчас по часам устройства (сервер не пускает его
	 * дальше своих). Поле, которого у KitsuLAN нет, — 501 на весь запрос: Fluxer откатит изменение,
	 * а не покажет несохранённое. Ответ — настройки после запроса; не применилось (у ядра новее) —
	 * Fluxer получает их и событием, иначе показывал бы своё.
	 */
	route('PATCH', '/users/@me/settings', async (request) => {
		const body = (request.body ?? {}) as Readonly<Record<string, unknown>>;
		const unknown = Object.keys(body).filter(
			(key) => !FIELDS.has(key) && key !== PREFERENCES && key !== PREFERENCES_BASE,
		);
		if (unknown.length > 0) {
			const message = `Таких настроек у KitsuLAN нет: ${unknown.join(', ')}`;
			throw fluxerError(request.method, request.path, 501, APIErrorCodes.NOT_IMPLEMENTED, message);
		}
		const patch: Patch = {issuedAtMs: BigInt(Date.now())};
		for (const [key, reader] of FIELDS) {
			if (!(key in body)) continue;
			const part = reader(body[key]);
			if (part === null) throw invalidField(request, key);
			Object.assign(patch, part);
		}
		if (PREFERENCES in body) Object.assign(patch, preferences(request, body));

		const response = await mutate(
			request,
			'setUserSettings',
			SetUserSettingsRequestSchema,
			patch,
			SetUserSettingsResponseSchema,
		).catch((error: unknown) => {
			throw conflictOf(request, error);
		});
		const settings = response.settings;
		if (settings === undefined) {
			const code = APIErrorCodes.INTERNAL_SERVER_ERROR;
			throw fluxerError(request.method, request.path, 502, code, 'Ядро не вернуло настройки');
		}
		request.gateway?.userSettingsObserved(settings);
		if (!response.applied) request.gateway?.refreshUserSettings();
		return accountSettings(settings, deviceLocale());
	}),
];
