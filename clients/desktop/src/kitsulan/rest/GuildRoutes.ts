// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщество: создание, настройки, владение, выход, роли, участники и баны — REST Fluxer →
// GuildService (шаг 5.2в, часть 3); поиск по участникам — часть 5 (Р76).

import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {corePermissions, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {guildMember, guildProperties, role} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {contentWarningText, invalidField, notSupported, rejectUnknown} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {guildTemplate} from '@app/kitsulan/rest/GuildTemplate';
import {imageError, imageField} from '@app/kitsulan/rest/ImageFields';
import {confirmation, confirmationError} from '@app/kitsulan/rest/PasskeyRoutes';
import {
	type BridgeGateway,
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {ConnectError} from '@connectrpc/connect';
import {isMentionReplyPreference} from '@fluxer/constants/src/UserConstants';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {
	ContentWarningLevel,
	GuildFeatures,
	GuildMFALevel,
	GuildSplashCardAlignment,
	GuildVerificationLevel,
	JoinSourceTypes,
	SystemChannelFlags,
} from '@fluxer/constants/src/GuildConstants';
import {MessageNotifications} from '@fluxer/constants/src/NotificationConstants';
import {
	type Guild,
	type Member,
	MemberJoinSource,
	MemberSort,
	SplashCardAlignment,
	VerificationLevel,
} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {NotificationLevel} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

type Body = Readonly<Record<string, unknown>>;

const bodyOf = (request: BridgeRequest): Body => (request.body ?? {}) as Body;
const guildIdOf = (request: BridgeRequest): bigint => snowflake(request.params.guild_id);

/** Число секунд из тела: не задано — undefined; не целое неотрицательное — ошибка поля. */
function seconds(request: BridgeRequest, body: Body, field: string): number | undefined {
	const value = body[field];
	if (value === undefined || value === null) return undefined;
	// Поле контракта — uint32: больше не уйдёт; пределы помельче проверит ядро.
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > 0xffffffff) {
		throw invalidField(request, field);
	}
	return value;
}

const profileFields = ['bio', 'pronouns', 'accent_color', 'profile_flags', 'avatar', 'banner'];

async function memberProfilePatch(request: BridgeRequest, body: Body) {
	if (!profileFields.some((field) => field in body)) return undefined;
	const text = (field: string) => {
		const value = body[field];
		if (value === null) return '';
		if (value !== undefined && typeof value !== 'string') throw invalidField(request, field);
		return value;
	};
	const number = (field: string, max: number, reset: number) => {
		const value = body[field];
		if (value === null) return reset;
		if (value === undefined) return undefined;
		if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > max) {
			throw invalidField(request, field);
		}
		return value;
	};
	return {
		bio: text('bio'),
		pronouns: text('pronouns'),
		accentColor: number('accent_color', 0xffffff, -1),
		profileFlags: number('profile_flags', 3, 0),
		avatarBlake3: await imageField(request, 'avatar', ProfileImageKind.AVATAR),
		bannerBlake3: await imageField(request, 'banner', ProfileImageKind.BANNER),
	};
}

/** Тайм-аут Fluxer (паритет 2.2): ISO-момент → мс; `null` — снять (0); поля нет — undefined. */
function timeoutOf(request: BridgeRequest, body: Body): bigint | undefined {
	if (!('communication_disabled_until' in body)) return undefined;
	const value = body.communication_disabled_until;
	if (value === null) return 0n;
	const ms = typeof value === 'string' ? Date.parse(value) : Number.NaN;
	if (Number.isNaN(ms)) throw invalidField(request, 'communication_disabled_until');
	return BigInt(ms);
}

function present<T>(request: BridgeRequest, value: T | undefined, what: string): T {
	if (value === undefined) {
		throw fluxerError(request.method, request.path, 502, APIErrorCodes.INTERNAL_SERVER_ERROR, `Ядро не вернуло ${what}`);
	}
	return value;
}

const guildShape = (guild: Guild) => ({...guildProperties(guild), roles: []});

const MEMBER_SEARCH_FIELDS = new Set([
	'query',
	'limit',
	'offset',
	'role_ids',
	'join_source_type',
	'source_invite_code',
	'sort_by',
	'sort_order',
	'joined_at_gte',
	'joined_at_lte',
	'user_created_at_gte',
	'user_created_at_lte',
]);

// У Fluxer создатель — 0, у ядра 0 означает неизвестный источник.
const JOIN_SOURCES = new Map<number, MemberJoinSource>([
	[JoinSourceTypes.CREATOR, MemberJoinSource.CREATOR],
	[JoinSourceTypes.INSTANT_INVITE, MemberJoinSource.INVITE],
	[JoinSourceTypes.VANITY_URL, MemberJoinSource.VANITY],
	[JoinSourceTypes.INSTANCE_HOME, MemberJoinSource.HOME],
	[JoinSourceTypes.DISCOVERY, MemberJoinSource.DIRECTORY],
]);
const CLIENT_JOIN_SOURCES = new Map(Array.from(JOIN_SOURCES, ([client, core]) => [core, client]));

function joinFilters(request: BridgeRequest, body: Body) {
	const sources = body.join_source_type ?? [];
	const codes = body.source_invite_code ?? [];
	if (!Array.isArray(sources)) throw invalidField(request, 'join_source_type');
	if (!Array.isArray(codes) || codes.some((code) => typeof code !== 'string')) {
		throw invalidField(request, 'source_invite_code');
	}
	const joinSources = sources.map((value: unknown) => {
		const source = typeof value === 'number' ? JOIN_SOURCES.get(value) : undefined;
		if (source === undefined) throw invalidField(request, 'join_source_type');
		return source;
	});
	return {joinSources, inviteCodes: codes};
}

const wholeNumber = (value: unknown): number =>
	typeof value === 'number' && Number.isFinite(value) ? Math.max(0, Math.floor(value)) : 0;

/** Секунды Unix Fluxer → мс ядра; верхняя граница — до конца своей секунды. 0 — без границы. */
const msFromSeconds = (value: unknown, endOfSecond: boolean): bigint =>
	typeof value === 'number' && Number.isFinite(value) && value > 0
		? BigInt(Math.floor(value)) * 1000n + (endOfSecond ? 999n : 0n)
		: 0n;

/**
 * Требование второго фактора от модераторов (паритет 2.3, Р364) — своя команда ядра с подтверждением владельца:
 * нет его — 403 `SUDO_MODE_REQUIRED`, Fluxer спросит пароль или ключ и повторит весь запрос.
 */
async function setSecondFactorRequired(request: BridgeRequest, guildId: bigint, level: unknown): Promise<void> {
	if (level !== GuildMFALevel.NONE && level !== GuildMFALevel.ELEVATED) throw invalidField(request, 'mfa_level');
	await request.api.guild
		.setSecondFactorRequired(
			{guildId, required: level === GuildMFALevel.ELEVATED, confirmation: confirmation(request)},
			{signal: request.signal},
		)
		.catch((error: unknown) => {
			throw confirmationError(request, error);
		});
}

/** Без пароля — 403 `SUDO_MODE_REQUIRED`: Fluxer спросит пароль и повторит запрос с ним. */
function passwordOf(request: BridgeRequest): string {
	const password = bodyOf(request).password;
	if (typeof password === 'string' && password.length > 0) return password;
	throw fluxerError(request.method, request.path, 403, APIErrorCodes.SUDO_MODE_REQUIRED, 'Нужен пароль');
}

/** Неверный пароль — ошибка у поля `password`: Fluxer спросит снова. */
function passwordError(request: BridgeRequest, error: unknown): unknown {
	const field = error instanceof ConnectError ? kitsulanError(error)?.fieldViolations[0]?.field : undefined;
	return field === 'password' ? invalidField(request, 'password', 'Неверный пароль') : error;
}

/** Уровень по умолчанию для участников без собственной настройки. */
function historyCutoff(request: BridgeRequest, value: unknown): bigint {
	const ms = typeof value === 'string' ? Date.parse(value) : NaN;
	if (!Number.isFinite(ms) || ms <= 0) throw invalidField(request, 'message_history_cutoff');
	return BigInt(ms);
}

function defaultLevel(request: BridgeRequest, value: unknown): NotificationLevel {
	if (value === MessageNotifications.ALL_MESSAGES) return NotificationLevel.ALL;
	if (value === MessageNotifications.ONLY_MENTIONS) return NotificationLevel.MENTIONS;
	if (value === MessageNotifications.NO_MESSAGES) return NotificationLevel.NONE;
	throw invalidField(request, 'default_message_notifications');
}

/**
 * Функции Fluxer — он шлёт их набором целиком: у ядра из них пауза инвайтов (Р44) и отдельный баннер
 * (Р289). Баннер, заставку, свой адрес и битрейт голоса мост выставляет сам — их в наборе пропустить.
 */
const DERIVED_FEATURES: ReadonlySet<string> = new Set([
	GuildFeatures.MEDIA_FILTER_OFF,
	GuildFeatures.MEDIA_FILTER_STRICT,
	GuildFeatures.MEDIA_FILTER_REQUIRED,
	GuildFeatures.VISITS_ENABLED,
	GuildFeatures.BANNER,
	GuildFeatures.INVITE_SPLASH,
	// Свой адрес — у каждого сообщества (Р364); сам адрес — `PATCH /guilds/:id/vanity-url`.
	GuildFeatures.VANITY_URL,
	GuildFeatures.AUDIO_BITRATE_128_KBPS,
	GuildFeatures.AUDIO_BITRATE_256_KBPS,
	GuildFeatures.AUDIO_BITRATE_384_KBPS,
]);

/** Функции Fluxer, которые сообщество включает само, → поле `UpdateGuild` ядра. */
const TOGGLED_FEATURES = {
	[GuildFeatures.INVITES_DISABLED]: 'invitesPaused',
	[GuildFeatures.DETACHED_BANNER]: 'detachedBanner',
	// Корона владельца и «гибкие имена» каналов (паритет 2.3, Р364).
	[GuildFeatures.HIDE_OWNER_CROWN]: 'hideOwnerCrown',
	[GuildFeatures.TEXT_CHANNEL_FLEXIBLE_NAMES]: 'flexibleChannelNames',
	// Запрет личных сообщений от участников (вкладка «Модерация», Р364).
	[GuildFeatures.MEMBER_DMS_DISABLED]: 'memberDmsDisabled',
	[GuildFeatures.CLONE_EMOJI_ENABLED]: 'allowEmojiCloning',
	[GuildFeatures.CLONE_STICKER_ENABLED]: 'allowStickerCloning',
} as const;

type ToggledFeatures = {[K in (typeof TOGGLED_FEATURES)[keyof typeof TOGGLED_FEATURES]]: boolean};

function featuresOf(request: BridgeRequest, value: unknown): ToggledFeatures {
	if (!Array.isArray(value)) throw invalidField(request, 'features');
	const unknown = value.filter((feature) => !(feature in TOGGLED_FEATURES) && !DERIVED_FEATURES.has(feature));
	if (unknown.length > 0) throw notSupported(request, `функции сообщества ${unknown.join(', ')}`);
	return {
		invitesPaused: value.includes(GuildFeatures.INVITES_DISABLED),
		detachedBanner: value.includes(GuildFeatures.DETACHED_BANNER),
		hideOwnerCrown: value.includes(GuildFeatures.HIDE_OWNER_CROWN),
		flexibleChannelNames: value.includes(GuildFeatures.TEXT_CHANNEL_FLEXIBLE_NAMES),
		memberDmsDisabled: value.includes(GuildFeatures.MEMBER_DMS_DISABLED),
		allowEmojiCloning: value.includes(GuildFeatures.CLONE_EMOJI_ENABLED),
		allowStickerCloning: value.includes(GuildFeatures.CLONE_STICKER_ENABLED),
	};
}

/** Канал настройки сообщества (Р364): `null` — убрать (0 у ядра). */
function settingChannel(request: BridgeRequest, field: string): bigint {
	const value = bodyOf(request)[field];
	if (value === null) return 0n;
	if (typeof value !== 'string') throw invalidField(request, field);
	return snowflake(value);
}

/** Время до переноса в AFK-канал: целые секунды; пределы (60–3600) проверяет ядро. */
function afkTimeout(request: BridgeRequest, value: unknown): number {
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) throw invalidField(request, 'afk_timeout');
	return value;
}

/** Флаги системного канала Fluxer: у ядра из них только «не сообщать о входе». */
function systemChannelFlags(request: BridgeRequest, value: unknown): boolean {
	if (typeof value !== 'number' || !Number.isInteger(value)) throw invalidField(request, 'system_channel_flags');
	return (value & SystemChannelFlags.SUPPRESS_JOIN_NOTIFICATIONS) !== 0;
}

/** Уровень проверки (паритет 2.3, Р364): Fluxer → ядро. */
const VERIFICATION_LEVELS: Readonly<Record<number, VerificationLevel>> = {
	[GuildVerificationLevel.NONE]: VerificationLevel.NONE,
	[GuildVerificationLevel.LOW]: VerificationLevel.LOW,
	[GuildVerificationLevel.MEDIUM]: VerificationLevel.MEDIUM,
	[GuildVerificationLevel.HIGH]: VerificationLevel.HIGH,
};

function verificationLevel(request: BridgeRequest, value: unknown): VerificationLevel {
	const level = typeof value === 'number' ? VERIFICATION_LEVELS[value] : undefined;
	if (level === undefined) throw invalidField(request, 'verification_level');
	return level;
}

/** Предупреждение о содержимом (Р364): «наследовать» Fluxer — выключено. */
function contentWarning(request: BridgeRequest, value: unknown): boolean {
	if (value === ContentWarningLevel.CONTENT_WARNING) return true;
	if (value === ContentWarningLevel.INHERIT) return false;
	throw invalidField(request, 'content_warning_level');
}

/** Выравнивание карточки на заставке: Fluxer → ядро. */
function splashAlignment(request: BridgeRequest, value: unknown): SplashCardAlignment {
	if (value === GuildSplashCardAlignment.CENTER) return SplashCardAlignment.CENTER;
	if (value === GuildSplashCardAlignment.LEFT) return SplashCardAlignment.LEFT;
	if (value === GuildSplashCardAlignment.RIGHT) return SplashCardAlignment.RIGHT;
	throw invalidField(request, 'splash_card_alignment');
}

/** Картинки сообщества (Р282, Р289): поле Fluxer → вид паспорта ядра. */
const GUILD_IMAGES = {
	icon: ProfileImageKind.GUILD_ICON,
	banner: ProfileImageKind.GUILD_BANNER,
	splash: ProfileImageKind.GUILD_SPLASH,
	embed_splash: ProfileImageKind.GUILD_EMBED_SPLASH,
} as const;

/** Отказ ядра у картинки (`icon_blake3`, `banner_blake3`…) → ошибка у поля Fluxer (`icon`, `banner`…). */
function guildImageError(request: BridgeRequest, error: unknown): unknown {
	const field = error instanceof ConnectError ? kitsulanError(error)?.fieldViolations[0]?.field : undefined;
	const fluxerField = field?.endsWith('_blake3') ? field.slice(0, -'_blake3'.length) : undefined;
	return fluxerField !== undefined && fluxerField in GUILD_IMAGES
		? imageError(request, error, fluxerField, [field ?? ''])
		: error;
}

/** Участник, известный сессии: роли меняются целым списком, а Fluxer шлёт одну. */
function knownMember(request: BridgeRequest, gateway: BridgeGateway, guildId: bigint, userId: bigint): Member {
	const member = gateway.translateContext().member(guildId, userId);
	if (member === undefined) {
		throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_MEMBER, 'Участник не найден');
	}
	return member;
}

function memberShape(gateway: BridgeGateway, member: Member) {
	const user = gateway.translateContext().user(member.userId);
	return {...guildMember(member, user !== undefined ? userCard(user) : unknownUser(member.userId)), guild_id: id(member.guildId)};
}

async function setRoles(request: BridgeRequest, add: boolean): Promise<undefined> {
	const gateway = requireGateway(request);
	const guildId = guildIdOf(request);
	const userId = snowflake(request.params.user_id);
	const roleId = snowflake(request.params.role_id);
	const member = knownMember(request, gateway, guildId, userId);
	const roleIds = add
		? [...new Set([...member.roleIds, roleId])]
		: member.roleIds.filter((existing) => existing !== roleId);
	await request.api.guild.updateMember(
		{guildId, userId, replaceRoles: true, roleIds},
		{signal: request.signal},
	);
	return undefined;
}

const GUILD_FIELDS = new Set([
	'explicit_content_filter',
	'message_history_cutoff',
	'name',
	'icon',
	'banner',
	'splash',
	'embed_splash',
	'splash_card_alignment',
	'default_message_notifications',
	'features',
	// Системный и AFK-канал (паритет 2.3, Р364).
	'system_channel_id',
	'system_channel_flags',
	'afk_channel_id',
	'afk_timeout',
	// Вкладка «Модерация» (паритет 2.3, Р364).
	'verification_level',
	'nsfw',
	'content_warning_level',
	'content_warning_text',
	// Требование второго фактора (Р364) и подтверждение к нему из окна sudo Fluxer.
	'mfa_level',
	'password',
	'mfa_method',
	'webauthn_response',
	'webauthn_challenge',
]);

function hoistPosition(request: BridgeRequest, value: unknown): number {
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 1 || value > 250) {
		throw invalidField(request, 'hoist_position');
	}
	return value;
}

const ROLE_FIELDS = new Set([
	'name',
	'color',
	'permissions',
	'hoist',
	'hoist_position',
	'mentionable',
	'icon',
	'unicode_emoji',
]);

export const GUILD_ROUTES: ReadonlyArray<Route> = [
	/**
	 * Новое сообщество. Значок (Р282) — в Kitsunebi до команды; структура из шаблона — вместе с командой (Р377).
	 * Каналы — по умолчанию ядра; гильдия придёт и событием `GuildCreated`.
	 */
	route('POST', '/guilds', async (request) => {
		const body = bodyOf(request);
		const template = body.template === undefined ? undefined : guildTemplate(body.template);
		if (template === null) throw invalidField(request, 'template');
		const icon = await imageField(request, 'icon', ProfileImageKind.GUILD_ICON);
		const response = await request.api.guild
			.createGuild(
				{template, name: typeof body.name === 'string' ? body.name : '', ...(icon !== undefined && {iconBlake3: icon})},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw guildImageError(request, error);
			});
		return guildShape(present(request, response.guild, 'сообщество'));
	}),

	/**
	 * Имя, картинки — значок, баннер, заставка, фон карточки (Р282, Р289), уведомления по умолчанию, пауза
	 * инвайтов, отдельный баннер. Остального у ядра нет — спрятано.
	 */
	route('PATCH', '/guilds/:guild_id', async (request) => {
		const body = bodyOf(request);
		rejectUnknown(request, body, GUILD_FIELDS);
		const guildId = guildIdOf(request);
		// Fluxer шлёт `mfa_level`, только когда владелец его меняет.
		if ('explicit_content_filter' in body && ![0, 1, 2].includes(body.explicit_content_filter as number)) {
			throw invalidField(request, 'explicit_content_filter');
		}
		if ('mfa_level' in body) await setSecondFactorRequired(request, guildId, body.mfa_level);
		const icon = await imageField(request, 'icon', GUILD_IMAGES.icon, guildId);
		const banner = await imageField(request, 'banner', GUILD_IMAGES.banner, guildId);
		const splash = await imageField(request, 'splash', GUILD_IMAGES.splash, guildId);
		const embedSplash = await imageField(request, 'embed_splash', GUILD_IMAGES.embed_splash, guildId);
		const response = await request.api.guild
			.updateGuild(
				{
					guildId,
					...(typeof body.name === 'string' && {name: body.name}),
					...(icon !== undefined && {iconBlake3: icon}),
					...(banner !== undefined && {bannerBlake3: banner}),
					...(splash !== undefined && {splashBlake3: splash}),
					...(embedSplash !== undefined && {embedSplashBlake3: embedSplash}),
					...('splash_card_alignment' in body && {
						splashCardAlignment: splashAlignment(request, body.splash_card_alignment),
					}),
					...('default_message_notifications' in body && {
						defaultNotificationLevel: defaultLevel(request, body.default_message_notifications),
					}),
					...('features' in body && featuresOf(request, body.features)),
					...('explicit_content_filter' in body && {explicitContentFilter: body.explicit_content_filter as number}),
					...('message_history_cutoff' in body && {
						messageHistoryCutoffMs: body.message_history_cutoff === null ? 0n : historyCutoff(request, body.message_history_cutoff),
					}),
					...('system_channel_id' in body && {systemChannelId: settingChannel(request, 'system_channel_id')}),
					...('system_channel_flags' in body && {
						suppressJoinNotices: systemChannelFlags(request, body.system_channel_flags),
					}),
					...('afk_channel_id' in body && {afkChannelId: settingChannel(request, 'afk_channel_id')}),
					...('afk_timeout' in body && {afkTimeoutS: afkTimeout(request, body.afk_timeout)}),
					...('verification_level' in body && {
						verificationLevel: verificationLevel(request, body.verification_level),
					}),
					...('nsfw' in body && {nsfw: body.nsfw === true}),
					...('content_warning_level' in body && {
						contentWarning: contentWarning(request, body.content_warning_level),
					}),
					...('content_warning_text' in body && {
						contentWarningText: contentWarningText(request, body.content_warning_text),
					}),
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw guildImageError(request, error);
			});
		return guildShape(present(request, response.guild, 'сообщество'));
	}),

	route('POST', '/guilds/:guild_id/delete', async (request) => {
		await request.api.guild.deleteGuild({guildId: guildIdOf(request)}, {signal: request.signal});
		return undefined;
	}),

	/** Передача владения (Р78) — с паролем владельца. */
	route('POST', '/guilds/:guild_id/transfer-ownership', async (request) => {
		const password = passwordOf(request);
		const response = await request.api.guild
			.transferOwnership(
				{guildId: guildIdOf(request), userId: snowflake(bodyOf(request).new_owner_id), password},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		return guildShape(present(request, response.guild, 'сообщество'));
	}),

	/** Свой адрес сообщества (паритет 2.3, Р364): код и сколько раз по нему вступили; `manage_guild`. */
	route('GET', '/guilds/:guild_id/vanity-url', async (request) => {
		const response = await request.api.guild.getVanityCode({guildId: guildIdOf(request)}, {signal: request.signal});
		return {code: response.code || null, uses: response.uses};
	}),

	/** Задать или убрать (`code: null`) свой адрес; сообщество придёт событием `GuildUpdated`. */
	route('PATCH', '/guilds/:guild_id/vanity-url', async (request) => {
		const code = bodyOf(request).code;
		const response = await request.api.guild.setVanityCode(
			{guildId: guildIdOf(request), code: typeof code === 'string' ? code : ''},
			{signal: request.signal},
		);
		return {code: response.code || null};
	}),

	route('DELETE', '/users/@me/guilds/:guild_id', async (request) => {
		await request.api.guild.leaveGuild(
			{guildId: guildIdOf(request), issuedAtMs: BigInt(Date.now()), deleteMyMessages: request.query.get('delete_messages') === 'true'},
			{signal: request.signal},
		);
		return undefined;
	}),

	// --- Роли ---

	route('POST', '/guilds/:guild_id/roles', async (request) => {
		const body = bodyOf(request);
		if (body.icon_source_role_id !== undefined && body.icon_source_role_id !== null) {
			throw notSupported(request, 'значок роли');
		}
		const response = await request.api.guild.createRole(
			{
				guildId: guildIdOf(request),
				name: typeof body.name === 'string' ? body.name : '',
				permissions: corePermissions(body.permissions),
				color: typeof body.color === 'number' ? body.color : 0,
			},
			{signal: request.signal},
		);
		return role(present(request, response.role, 'роль'));
	}),

	// До /roles/:role_id — мост выбирает первый подходящий маршрут.
	route('PATCH', '/guilds/:guild_id/roles/hoist-positions', async (request) => {
		const body = request.body;
		if (!Array.isArray(body)) throw invalidField(request, 'roles');
		const positions = (body as Array<{id?: unknown; hoist_position?: unknown} | null>).map((item) => ({
			roleId: snowflake(item?.id),
			hoistPosition: hoistPosition(request, item?.hoist_position),
		}));
		const response = await request.api.guild.setRoleHoistPositions(
			{guildId: guildIdOf(request), positions},
			{signal: request.signal},
		);
		return response.roles.map(role);
	}),

	route('DELETE', '/guilds/:guild_id/roles/hoist-positions', async (request) => {
		await request.api.guild.resetRoleHoistPositions({guildId: guildIdOf(request)}, {signal: request.signal});
		return undefined;
	}),

	/**
	 * Правка роли. Значок (Р292): картинка data URL грузится по паспорту ядра `GUILD_ROLE_ICON`,
	 * `null` — убрать; или Unicode-эмодзи (`unicode_emoji`) — заданное одно убирает другое у ядра.
	 */
	route('PATCH', '/guilds/:guild_id/roles/:role_id', async (request) => {
		const body = bodyOf(request);
		rejectUnknown(request, body, ROLE_FIELDS);
		const guildId = guildIdOf(request);
		const icon = await imageField(request, 'icon', ProfileImageKind.GUILD_ROLE_ICON, guildId);
		const unicodeEmoji = body.unicode_emoji;
		const response = await request.api.guild
			.updateRole(
				{
					guildId,
					roleId: snowflake(request.params.role_id),
					...(typeof body.name === 'string' && {name: body.name}),
					...(typeof body.color === 'number' && {color: body.color}),
					...('permissions' in body && {permissions: corePermissions(body.permissions)}),
					...(typeof body.hoist === 'boolean' && {hoist: body.hoist}),
					...('hoist_position' in body && {
						hoistPosition: body.hoist_position === null ? 0 : hoistPosition(request, body.hoist_position),
					}),
					...(typeof body.mentionable === 'boolean' && {mentionable: body.mentionable}),
					...(icon !== undefined && {iconBlake3: icon}),
					...('unicode_emoji' in body && {unicodeEmoji: typeof unicodeEmoji === 'string' ? unicodeEmoji : ''}),
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw imageError(request, error, 'icon', ['icon_blake3']);
			});
		return role(present(request, response.role, 'роль'));
	}),

	route('DELETE', '/guilds/:guild_id/roles/:role_id', async (request) => {
		await request.api.guild.deleteRole(
			{guildId: guildIdOf(request), roleId: snowflake(request.params.role_id)},
			{signal: request.signal},
		);
		return undefined;
	}),

	/**
	 * Порядок ролей одной записью (`ReorderRoles`). Fluxer шлёт роли, которые может двигать, с
	 * позициями (выше — больше); ядру — тот же набор снизу вверх. Остальные роли остаются на местах.
	 */
	route('PATCH', '/guilds/:guild_id/roles', async (request) => {
		const body = request.body;
		if (!Array.isArray(body)) throw invalidField(request, 'roles');
		const roleIds = (body as Array<{id?: unknown; position?: unknown} | null>)
			.map((item) => ({id: snowflake(item?.id), position: typeof item?.position === 'number' ? item.position : 0}))
			.sort((a, b) => a.position - b.position)
			.map((item) => item.id);
		const response = await request.api.guild.reorderRoles(
			{guildId: guildIdOf(request), roleIds},
			{signal: request.signal},
		);
		return response.roles.map(role);
	}),

	// --- Участники ---

	/**
	 * Ник; свой — `@me`. Голос (Ш7, Р259): `mute` и `deaf` — заглушить и оглушить во всём сообществе,
	 * `channel_id` — перенести в голосовой канал или отключить (`null`); `connection_id` — одно
	 * подключение человека, без него — все (Р369). Тайм-аут (паритет 2.2, `Capabilities.moderationExtras`):
	 * `communication_disabled_until` — до какого момента (ISO) или `null` — снять, `timeout_reason` или
	 * причина из заголовка. Профиль меняет только сам участник.
	 */
	route('PATCH', '/guilds/:guild_id/members/:user_id', async (request) => {
		const gateway = requireGateway(request);
		const body = bodyOf(request);
		const known = ['nick', 'mute', 'deaf', 'channel_id', 'connection_id'];
		if (request.params.user_id === '@me') known.push('mention_flags');
		const mentionFlags = body.mention_flags;
		if (mentionFlags !== undefined && !isMentionReplyPreference(mentionFlags)) throw invalidField(request, 'mention_flags');
		if (KitsulanCapabilities.guildProfiles && request.params.user_id === '@me') known.push(...profileFields);
		if (KitsulanCapabilities.moderationExtras) known.push('communication_disabled_until', 'timeout_reason');
		rejectUnknown(request, body, new Set(known));
		const param = request.params.user_id;
		const userId = param === '@me' ? gateway.translateContext().selfId : snowflake(param);
		const guildId = guildIdOf(request);
		if ('channel_id' in body) {
			const channelId = body.channel_id;
			if (channelId !== null && typeof channelId !== 'string') throw invalidField(request, 'channel_id');
			const connectionId = body.connection_id;
			if (connectionId !== undefined && connectionId !== null && typeof connectionId !== 'string') {
				throw invalidField(request, 'connection_id');
			}
			await request.api.guild.moveVoiceMember(
				{
					guildId,
					userId,
					channelId: channelId === null ? 0n : snowflake(channelId),
					connectionId: connectionId ? snowflake(connectionId) : 0n,
				},
				{signal: request.signal},
			);
		}
		const flag = (field: 'mute' | 'deaf'): boolean | undefined => {
			const value = body[field];
			if (value === undefined || value === null) return undefined;
			if (typeof value !== 'boolean') throw invalidField(request, field);
			return value;
		};
		const voiceMute = flag('mute');
		const voiceDeaf = flag('deaf');
		const timeoutUntilMs = timeoutOf(request, body);
		const response = await request.api.guild.updateMember(
			{
				guildId,
				userId,
				mentionFlags,
				profile: await memberProfilePatch(request, body),
				...('nick' in body && {nickname: typeof body.nick === 'string' ? body.nick : ''}),
				...(voiceMute !== undefined && {voiceMute}),
				...(voiceDeaf !== undefined && {voiceDeaf}),
				...(timeoutUntilMs !== undefined && {
					timeoutUntilMs,
					timeoutReason: typeof body.timeout_reason === 'string' ? body.timeout_reason : (request.reason ?? ''),
				}),
			},
			{signal: request.signal},
		);
		return memberShape(gateway, present(request, response.member, 'участника'));
	}),

	route('PUT', '/guilds/:guild_id/members/:user_id/roles/:role_id', (request) => setRoles(request, true)),
	route('DELETE', '/guilds/:guild_id/members/:user_id/roles/:role_id', (request) => setRoles(request, false)),

	/** Исключить; причина — из заголовка Fluxer, ядро пишет её в журнал действий (Р363). */
	route('DELETE', '/guilds/:guild_id/members/:user_id', async (request) => {
		await request.api.guild.kickMember(
			{guildId: guildIdOf(request), userId: snowflake(request.params.user_id), reason: request.reason ?? ''},
			{signal: request.signal},
		);
		return undefined;
	}),

	/**
	 * Страница участников (Р76): имя или id, роли (нужны все), время вступления и учётной записи,
	 * порядок, страницы. Источники вступления приходят отдельно с правом manage_guild.
	 */
	route('POST', '/guilds/:guild_id/members-search', async (request) => {
		const body = bodyOf(request);
		rejectUnknown(request, body, MEMBER_SEARCH_FIELDS);
		const guildId = guildIdOf(request);
		const response = await request.api.guild.searchMembers(
			{
				guildId,
				query: typeof body.query === 'string' ? body.query : '',
				roleIds: Array.isArray(body.role_ids) ? body.role_ids.map((roleId) => snowflake(String(roleId))) : [],
				// Релевантности у ядра нет — тогда по имени пользователя.
				sort: body.sort_by === 'relevance' ? MemberSort.USERNAME : MemberSort.JOINED_AT,
				descending: body.sort_order === 'desc',
				offset: wholeNumber(body.offset),
				limit: wholeNumber(body.limit),
				...joinFilters(request, body),
				joinedSinceMs: msFromSeconds(body.joined_at_gte, false),
				joinedUntilMs: msFromSeconds(body.joined_at_lte, true),
				createdSinceMs: msFromSeconds(body.user_created_at_gte, false),
				createdUntilMs: msFromSeconds(body.user_created_at_lte, true),
			},
			{signal: request.signal},
		);
		const users = new Map(response.users.map((user) => [user.userId, user]));
		const joinInfo = new Map(response.joinInfo.map((info) => [info.userId, info]));
		const members = response.members.map((member) => {
			const info = joinInfo.get(member.userId);
			const user = users.get(member.userId);
			const card = user !== undefined ? userCard(user) : unknownUser(member.userId);
			return {
				id: `${id(member.guildId)}:${id(member.userId)}`,
				guild_id: id(member.guildId),
				user_id: id(member.userId),
				username: card.username,
				discriminator: card.discriminator,
				global_name: card.global_name ?? null,
				nickname: member.nickname || null,
				role_ids: member.roleIds.map(id),
				joined_at: Number(member.joinedAtMs / 1000n),
				supplemental: {
					join_source_type: info ? CLIENT_JOIN_SOURCES.get(info.source) ?? null : null,
					source_invite_code: info?.inviteCode || null,
					inviter_id: info?.inviterId ? id(info.inviterId) : null,
				},
				is_bot: card.bot === true,
			};
		});
		return {
			guild_id: id(guildId),
			members,
			page_result_count: members.length,
			total_result_count: response.total,
			indexing: false,
		};
	}),

	/**
	 * Бан с причиной. Паритет 2.2 (`Capabilities.moderationExtras`): `ban_duration_seconds` — бан на срок,
	 * `delete_message_seconds` (или устаревшее `delete_message_days`) — удалить сообщения за последние секунды;
	 * пределы проверяет ядро.
	 */
	route('PUT', '/guilds/:guild_id/bans/:user_id', async (request) => {
		const body = bodyOf(request);
		const days = seconds(request, body, 'delete_message_days') ?? 0;
		const deleteMessageS = seconds(request, body, 'delete_message_seconds') ?? days * 86400;
		const durationS = seconds(request, body, 'ban_duration_seconds') ?? 0;
		if (!KitsulanCapabilities.moderationExtras && deleteMessageS > 0) {
			throw notSupported(request, 'удаление сообщений при бане');
		}
		if (!KitsulanCapabilities.moderationExtras && durationS > 0) throw notSupported(request, 'бан на срок');
		await request.api.guild.banMember(
			{
				guildId: guildIdOf(request),
				userId: snowflake(request.params.user_id),
				reason: typeof body.reason === 'string' ? body.reason : (request.reason ?? ''),
				durationS,
				deleteMessageS,
			},
			{signal: request.signal},
		);
		return undefined;
	}),

	route('DELETE', '/guilds/:guild_id/bans/:user_id', async (request) => {
		await request.api.guild.unbanMember(
			{guildId: guildIdOf(request), userId: snowflake(request.params.user_id)},
			{signal: request.signal},
		);
		return undefined;
	}),

	route('GET', '/guilds/:guild_id/bans', async (request) => {
		const response = await request.api.guild.listBans({guildId: guildIdOf(request)}, {signal: request.signal});
		const users = new Map(response.users.map((user) => [user.userId, user]));
		return response.bans.map((ban) => {
			const user = users.get(ban.userId);
			return {
				user: user !== undefined ? userCard(user) : unknownUser(ban.userId),
				reason: ban.reason || null,
				moderator_id: ban.bannedById !== 0n ? id(ban.bannedById) : null,
				banned_at: isoFromMs(ban.bannedAtMs),
				// Бан на срок (паритет 2.2).
				expires_at: ban.expiresAtMs > 0n ? isoFromMs(ban.expiresAtMs) : null,
			};
		});
	}),
];

