// SPDX-License-Identifier: AGPL-3.0-or-later
// Учётная запись и профили: REST Fluxer → IdentityService.

import type {ProfileWire} from '@app/features/user/models/Profile';
import {profileConnection} from '@app/kitsulan/gateway/translate/Connections';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {guildMember} from '@app/kitsulan/gateway/translate/Guild';
import {ownProfile, selfUpdate, selfUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {previewBadges} from '@app/kitsulan/ProfileBadges';
import {hasUserFlag, hex, id, snowflake, userBanner} from '@app/kitsulan/rest/Convert';
import {invalidField, rejectUnknown} from '@app/kitsulan/rest/ChannelRoutes';
import {imageField} from '@app/kitsulan/rest/ImageFields';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {customBadgeIdFromProfileBadgeKey} from '@fluxer/constants/src/BadgeConstants';
import {isMentionReplyPreference} from '@fluxer/constants/src/UserConstants';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import type {AuthSessionResponse} from '@fluxer/schema/src/domains/auth/AuthSchemas';
import {ClientKind} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {
	AccountDeletionBlockedSchema,
	type Device,
	ProfileImageKind,
	type User,
	UserFlag,
} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';
import {confirmation, confirmationError} from '@app/kitsulan/rest/PasskeyRoutes';

type Body = Readonly<Record<string, unknown>>;

const bodyOf = (request: BridgeRequest): Body => (request.body ?? {}) as Body;

function invalidForm(request: BridgeRequest, field: string, message: string) {
	return fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, message, [
		{path: field, message},
	]);
}

const notSupported = (request: BridgeRequest, keys: ReadonlyArray<string>) =>
	fluxerError(
		request.method,
		request.path,
		501,
		APIErrorCodes.NOT_IMPLEMENTED,
		`Этого в профиле KitsuLAN нет: ${keys.join(', ')}`,
	);

function presentUser(request: BridgeRequest, user: User | undefined): User {
	if (user === undefined) {
		const code = APIErrorCodes.INTERNAL_SERVER_ERROR;
		throw fluxerError(request.method, request.path, 502, code, 'Ядро не вернуло пользователя');
	}
	return user;
}

const PROFILE_FIELDS = new Set([
	'mention_flags', 'username', 'global_name', 'avatar', 'banner', 'bio', 'pronouns', 'accent_color', 'timezone', 'timezone_privacy_flags',
	'hidden_profile_badges',
]);

function hiddenBadgeKeys(request: BridgeRequest): string[] | undefined {
	const keys = bodyOf(request).hidden_profile_badges;
	if (keys === undefined) return undefined;
	if (!Array.isArray(keys) || keys.some((key) =>
		typeof key !== 'string' || (key !== 'instance_admin' && customBadgeIdFromProfileBadgeKey(key) === null),
	)) {
		throw invalidForm(request, 'hidden_profile_badges', 'Неизвестный значок профиля');
	}
	return keys;
}

function profileNumber(request: BridgeRequest, field: 'accent_color' | 'timezone_privacy_flags', max: number) {
	const value = bodyOf(request)[field];
	if (value === undefined) return undefined;
	if (value === null && field === 'accent_color') return -1;
	if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > max) {
		throw invalidForm(request, field, 'Неверное значение');
	}
	return value;
}

/** Строка или null — убрать, нет поля — не менять. */
function aboutField(request: BridgeRequest, field: 'bio' | 'pronouns' | 'timezone'): string | undefined {
	const value = bodyOf(request)[field];
	if (value === undefined) return undefined;
	if (value === null) return '';
	if (typeof value !== 'string') throw invalidForm(request, field, 'Неверное значение');
	return value;
}

/** Ошибка поля ядра (`username`, `display_name`) → ошибка у поля формы Fluxer. */
function profileError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	if (error.code !== Code.AlreadyExists && error.code !== Code.InvalidArgument) return error;
	const violation = kitsulanError(error)?.fieldViolations[0];
	const field =
		violation?.field === 'display_name'
			? 'global_name'
			: violation?.field === 'avatar_blake3'
				? 'avatar'
				: violation?.field === 'banner_blake3'
					? 'banner'
					: violation?.field ?? 'username';
	return invalidForm(request, field, violation ? fieldText(violation) : error.rawMessage);
}

const text = (request: BridgeRequest, key: string): string => {
	const value = bodyOf(request)[key];
	return typeof value === 'string' ? value : '';
};

/** Ошибка кода из приложения или поля формы ядра → ошибка у поля формы Fluxer (Ш5.5а). */
function totpError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	const violation = kitsulanError(error)?.fieldViolations[0];
	if (error.code === Code.PermissionDenied) {
		// Неверный код при выключении — у поля `code`; иначе не подошло подтверждение (пароль или ключ).
		if (violation?.field === 'code') return invalidForm(request, 'code', fieldText(violation));
		return confirmationError(request, error);
	}
	if (error.code === Code.InvalidArgument) {
		return invalidForm(request, 'code', violation ? fieldText(violation) : connectErrorText(error));
	}
	return error;
}

/**
 * Отказ ядра в удалении учётной записи (Р287) → ошибка Fluxer: свои сообщества — `USER_OWNS_GUILDS`
 * (Fluxer и сам предупреждает до запроса), последний администратор — сообщение ядра; не подошло
 * подтверждение — у поля окна sudo (`confirmationError`).
 */
function deletionError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	if (error.code === Code.PermissionDenied) return confirmationError(request, error);
	const blocked = error.findDetails(AccountDeletionBlockedSchema)[0];
	if (blocked === undefined) return error;
	const code = blocked.ownedGuildIds.length > 0 ? APIErrorCodes.USER_OWNS_GUILDS : APIErrorCodes.BAD_REQUEST;
	return fluxerError(request.method, request.path, 400, code, connectErrorText(error));
}

const backupCodes = (codes: ReadonlyArray<string>) => ({
	backup_codes: codes.map((code) => ({code, consumed: false})),
});

function passwordError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	if (error.code === Code.PermissionDenied) return confirmationError(request, error);
	if (error.code === Code.InvalidArgument) return invalidForm(request, 'new_password', error.rawMessage);
	return error;
}

const CLIENT_NAMES: Readonly<Partial<Record<ClientKind, string>>> = {
	[ClientKind.DESKTOP]: 'KitsuLAN Desktop',
	[ClientKind.WEB]: 'KitsuLAN Web',
	[ClientKind.MOBILE]: 'KitsuLAN Mobile',
	[ClientKind.BOT]: 'Bot',
};

/**
 * Устройство ядра — сессия Fluxer. Имя устройства («Chrome, macOS») Fluxer показывает строкой
 * «Устройство», вид клиента — строкой «Клиент». Адреса и места у ядра нет.
 */
function authSession(device: Device): AuthSessionResponse {
	return {
		id_hash: id(device.deviceId),
		client_info: {
			...(device.name !== '' && {os: device.name}),
			...(CLIENT_NAMES[device.kind] !== undefined && {platform: CLIENT_NAMES[device.kind]}),
			device: device.kind === ClientKind.MOBILE ? 'mobile' : 'desktop',
		},
		masked_ip: null,
		approx_last_used_at: device.lastSeenAtMs > 0n ? isoFromMs(device.lastSeenAtMs) : null,
		current: device.current,
	};
}

export const ACCOUNT_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/users/@me/themes', async (request) => {
		const {css} = bodyOf(request);
		if (typeof css !== 'string' || !css.trim()) throw invalidField(request, 'css');
		if (new TextEncoder().encode(css).length > 8 * 1024 * 1024) {
			throw fluxerError(request.method, request.path, 413, APIErrorCodes.FILE_SIZE_TOO_LARGE, 'Theme exceeds 8 MiB');
		}
		const {theme} = await request.api.link.shareTheme({css}, {signal: request.signal});
		if (!theme) throw new Error('Missing theme code');
		return {id: theme.code};
	}),
	route('PUT', '/users/@me/notes/:user_id', async (request) => {
		const body = bodyOf(request);
		rejectUnknown(request, body, new Set(['note']));
		if (body.note !== null && typeof body.note !== 'string') throw invalidField(request, 'note');
		await request.api.identity.setUserNote(
			{targetId: snowflake(request.params.user_id), note: body.note ?? ''},
			{signal: request.signal},
		);
		return undefined;
	}),

	route('POST', '/users/@me/profile-badges/preview', async (request) => {
		const hidden = hiddenBadgeKeys(request);
		// Только предпросмотр. Для чужого профиля решение о показе принимает ядро.
		const context = requireGateway(request).translateContext();
		const self = presentUser(request, context.user(context.selfId));
		const {about} = await request.api.identity.getUserProfile({userId: context.selfId}, {signal: request.signal});
		return previewBadges(
			hasUserFlag(self, UserFlag.INSTANCE_ADMIN),
			about?.instanceBadges ?? [],
			hidden ?? ownProfile(about).hidden_profile_badges,
			request.api.baseUrl,
		);
	}),

	/** Своя учётная запись: Fluxer спрашивает её при входе и переключении учётных записей. */
	route('GET', '/users/@me', async (request) => {
		const account = (await request.api.identity.getAccount({}, {signal: request.signal})).account;
		return selfUser(
			presentUser(request, account?.user),
			account?.passwordChangedAtMs,
			account?.totpEnabled,
			account?.about,
			account?.passkeyMfa,
		);
	}),

	/** Снимок своего профиля приходит в ответе и на остальные устройства через UserUpdated. */
	route('PATCH', '/users/@me', async (request) => {
		const body = bodyOf(request);
		const unknown = Object.keys(body).filter((key) => !PROFILE_FIELDS.has(key));
		if (unknown.length > 0) throw notSupported(request, unknown);
		const mentionFlags = body.mention_flags;
		if (mentionFlags !== undefined && !isMentionReplyPreference(mentionFlags)) throw invalidField(request, 'mention_flags');
		const username = body.username;
		const name = body.global_name;
		if (username !== undefined && typeof username !== 'string') {
			throw invalidForm(request, 'username', 'Неверное имя пользователя');
		}
		if (name !== undefined && name !== null && typeof name !== 'string') {
			throw invalidForm(request, 'global_name', 'Неверное имя');
		}
		const bio = aboutField(request, 'bio');
		const pronouns = aboutField(request, 'pronouns');
		const hidden = hiddenBadgeKeys(request);
		const timezone = aboutField(request, 'timezone');
		const accentColor = profileNumber(request, 'accent_color', 0xffffff);
		const timezonePrivacyFlags = profileNumber(request, 'timezone_privacy_flags', 7);
		// Картинки — сначала в Kitsunebi, потом ядру одним изменением профиля вместе с именами.
		const avatar = await imageField(request, 'avatar', ProfileImageKind.AVATAR);
		const banner = await imageField(request, 'banner', ProfileImageKind.BANNER);
		const response = await request.api.identity
			.updateProfile(
				{
					mentionFlags,
					...(username !== undefined && {username}),
					...(name !== undefined && {displayName: name ?? ''}),
					...(avatar !== undefined && {avatarBlake3: avatar}),
					...(banner !== undefined && {bannerBlake3: banner}),
					...(bio !== undefined && {bio}),
					...(pronouns !== undefined && {pronouns}),
					...(hidden !== undefined && {
						hideAdminBadge: hidden.includes('instance_admin'),
						hiddenInstanceBadges: {
							ids: hidden.filter((key) => key !== 'instance_admin').map((key) => BigInt(key.slice('custom:'.length))),
						},
					}),
					...(timezone !== undefined && {timezone}),
					...(accentColor !== undefined && {accentColor}),
					...(timezonePrivacyFlags !== undefined && {timezonePrivacyFlags}),
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw profileError(request, error);
			});
		// Ответ несёт свои «о себе» и местоимения (Р293): форма профиля берёт их отсюда.
		return {
			...selfUpdate(presentUser(request, response.user)),
			...ownProfile(response.about),
		};
	}),

	/**
	 * Смена пароля. Сессии остальных устройств гаснут, эта остаётся: Fluxer получает тот же токен
	 * и id своего устройства.
	 */
	route('POST', '/users/@me/password', async (request) => {
		// Забывший пароль подтверждает ключом для восстановления (Ш5.5): текущий пароль не нужен.
		const confirm = confirmation(request, 'currentPassword');
		const next = bodyOf(request).new_password;
		if (typeof next !== 'string') throw invalidForm(request, 'new_password', 'Нужен новый пароль');
		await request.api.identity
			.changePassword(
				{confirmation: confirm, newPassword: next},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		const devices = await request.api.identity.listDevices({}, {signal: request.signal});
		const current = devices.devices.find((device) => device.current);
		return {token: request.token ?? '', auth_session_id_hash: current !== undefined ? id(current.deviceId) : ''};
	}),

	/**
	 * Своё о безопасности для настроек (`auth/AccountSecurity`): сколько кодов восстановления
	 * осталось и когда сменён пароль. Коды ядра (Р12) — вместо набора Fluxer
	 * (`/users/@me/recovery-kit`); новый набор — с текущим паролем, как смена пароля.
	 */
	route('GET', '/users/@me/security', async (request) => {
		const account = (await request.api.identity.getAccount({}, {signal: request.signal})).account;
		const changedAt = account?.passwordChangedAtMs ?? 0n;
		return {
			codes_left: account?.recoveryCodesLeft ?? 0,
			password_changed_at: changedAt > 0n ? isoFromMs(changedAt) : null,
		};
	}),

	route('POST', '/users/@me/recovery-codes', async (request) => {
		const response = await request.api.identity
			.regenerateRecoveryCodes({confirmation: confirmation(request)}, {signal: request.signal})
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		return {codes: response.recoveryCodes};
	}),

	/**
	 * Включить вход с кодом из приложения (Ш5.5а, П8, П9): секрет создал экран Fluxer, ядро проверяет его и
	 * первый код. Новые резервные коды второго фактора показываем один раз.
	 */
	route('POST', '/users/@me/mfa/totp/enable', async (request) => {
		const confirm = confirmation(request);
		const response = await request.api.identity
			.enableTotp(
				{
					secret: text(request, 'secret'),
					code: text(request, 'code'),
					confirmation: confirm,
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw totpError(request, error);
			});
		return backupCodes(response.backupCodes);
	}),

	/**
	 * Удалить свою учётную запись (Р92, Р287): после пароля — через срок надгробие, все сессии гаснут; вход
	 * до срока отменяет удаление. Fluxer после ответа уходит на страницу входа.
	 */
	route('POST', '/users/@me/delete', async (request) => {
		const response = await request.api.identity
			.deleteAccount({confirmation: confirmation(request)}, {signal: request.signal})
			.catch((error: unknown) => {
				throw deletionError(request, error);
			});
		return {pending_deletion_at: isoFromMs(response.deletionAtMs)};
	}),

	/** Выключить — текущим кодом из приложения. */
	route('POST', '/users/@me/mfa/totp/disable', async (request) => {
		await request.api.identity
			.disableTotp({code: text(request, 'code')}, {signal: request.signal})
			.catch((error: unknown) => {
				throw totpError(request, error);
			});
		return undefined;
	}),

	route('PUT', '/users/@me/mfa/webauthn/two-factor', async (request) => {
		const response = await request.api.identity
			.setPasskeySecondFactor(
				{enabled: bodyOf(request).enabled === true, confirmation: confirmation(request)},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw confirmationError(request, error);
			});
		return backupCodes(response.backupCodes);
	}),

	// Р407. Набор второго фактора нельзя прочитать повторно.
	route('POST', '/users/@me/mfa/backup-codes', async (request) => {
		if (bodyOf(request).regenerate !== true) {
			throw invalidForm(request, 'regenerate', 'Резервные коды показываются один раз — создайте новые');
		}
		const response = await request.api.identity
			.regenerateBackupCodes({confirmation: confirmation(request)}, {signal: request.signal})
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		return backupCodes(response.backupCodes);
	}),

	route('GET', '/auth/sessions', async (request) => {
		const response = await request.api.identity.listDevices({}, {signal: request.signal});
		return response.devices.map(authSession);
	}),

	/** Пароль Fluxer здесь не спрашивает, ядро — тоже: отозвать можно только своё устройство. */
	route('POST', '/auth/sessions/logout', async (request) => {
		const ids = bodyOf(request).session_id_hashes;
		if (!Array.isArray(ids)) throw invalidForm(request, 'session_id_hashes', 'Нужен список устройств');
		await Promise.all(
			ids.map((deviceId) =>
				request.api.identity.revokeDevice({deviceId: snowflake(deviceId)}, {signal: request.signal}),
			),
		);
		return undefined;
	}),

	/**
	 * Профиль — из памяти сессии: карточка, участие в гильдии запроса, общие гильдии. Общие — те,
	 * где сессия видела пользователя участником (куски участников, события, сообщения): других
	 * участников, кроме себя, ядро в `Synced` не шлёт (Р21). Подробности профиля, местное время
	 * и общих друзей запрашиваем отдельно с проверкой видимости на сервере.
	 */
	route('GET', '/users/:user_id/profile', async (request) => {
		const context = requireGateway(request).translateContext();
		const userId = request.params.user_id === '@me' ? context.selfId : snowflake(request.params.user_id);
		const user = context.user(userId);
		if (user === undefined) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_USER, 'Пользователь не найден');
		}
		const card = userCard(user);
		const guildId = snowflake(request.query.get('guild_id') ?? '');
		const details = await request.api.identity
			.getUserProfile({userId, guildId}, {signal: request.signal})
			.catch(() => undefined);
		const about = details?.about;
		const local = details?.guildProfile;
		const member = guildId !== 0n ? context.member(guildId, userId) : undefined;
		const mutualGuilds = userId === context.selfId ? [] : context.memberGuildIds(userId);
		const profile: ProfileWire = {
			profile_limited: details?.profileLimited ?? true,
			user: userId === context.selfId ? selfUpdate(user) : card,
			// Идентификатор часового пояса в публичный профиль не попадает.
			user_profile: {
				banner_color: null,
				banner: userBanner(details?.user),
				accent_color: about?.accentColor ?? null,
				bio: about?.bio || null,
				pronouns: about?.pronouns || null,
			},
			timezone_offset: details?.timezoneOffset ?? null,
			...(local !== undefined && {
				guild_member_profile: {
					bio: local.bio || null,
					pronouns: local.pronouns || null,
					accent_color: local.accentColor ?? null,
					banner: local.bannerBlake3.length ? hex(local.bannerBlake3) : null,
					banner_color: null,
				},
			}),
			...(local && member && {guild_member: guildMember(member, card)}),
			profile_badges: previewBadges(
				about?.adminBadgeVisible ?? false,
				about?.instanceBadges ?? [],
				ownProfile(about).hidden_profile_badges,
				request.api.baseUrl,
			).profile_badges,
			mutual_friends: details?.mutualFriends.map((friend) => userCard(friend)) ?? [],
			mutual_guilds: mutualGuilds.map((guild) => ({
				id: id(guild),
				nick: context.member(guild, userId)?.nickname || null,
			})),
			connected_accounts: details?.connections.map(profileConnection) ?? [],
		};
		return profile;
	}),
];
