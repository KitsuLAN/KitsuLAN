// SPDX-License-Identifier: AGPL-3.0-or-later
// Учётная запись: своя запись, профиль (имя пользователя и отображаемое), пароль, устройства — REST Fluxer →
// IdentityService (шаг 5.2в); чужой профиль — из памяти сессии, без сети.

import type {ProfileWire} from '@app/features/user/models/Profile';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {guildMember} from '@app/kitsulan/gateway/translate/Guild';
import {selfUpdate, selfUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {id, snowflake, userBanner} from '@app/kitsulan/rest/Convert';
import {imageField} from '@app/kitsulan/rest/ImageFields';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import type {AuthSessionResponse} from '@fluxer/schema/src/domains/auth/AuthSchemas';
import {ClientKind} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {
	AccountDeletionBlockedSchema,
	type Device,
	ProfileImageKind,
	type User,
} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';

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

/** Поля профиля Fluxer, которые есть у ядра: имена, аватар и баннер (30.11, Р22). */
const PROFILE_FIELDS = new Set(['username', 'global_name', 'avatar', 'banner', 'bio', 'pronouns']);

/** «О себе» и местоимения (Р293): строка или null — убрать; нет поля — не менять. */
function aboutField(request: BridgeRequest, field: 'bio' | 'pronouns'): string | undefined {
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
					: 'username';
	return invalidForm(request, field, violation ? fieldText(violation) : error.rawMessage);
}

/**
 * Без текущего пароля — 403 `SUDO_MODE_REQUIRED`: Fluxer спросит пароль и повторит запрос с ним
 * (`password`). Неверный — ошибка у поля `password`: Fluxer спросит снова. Способ подтверждения —
 * только пароль, и при включённом коде из приложения (П10): иначе Fluxer спросил бы код.
 */
function currentPassword(request: BridgeRequest): string {
	const password = bodyOf(request).password;
	if (typeof password === 'string' && password.length > 0) return password;
	const error = fluxerError(request.method, request.path, 403, APIErrorCodes.SUDO_MODE_REQUIRED, 'Нужен текущий пароль');
	Object.assign(error.body as object, {
		methods: {password: true, totp: false, webauthn: false, backup_codes: false, email_code: false},
	});
	throw error;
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
		// Неверный код при выключении — у поля `code`; иначе не подошло подтверждение паролем.
		if (violation?.field === 'code') return invalidForm(request, 'code', fieldText(violation));
		return invalidForm(request, 'password', 'Неверный пароль');
	}
	if (error.code === Code.InvalidArgument) {
		return invalidForm(request, 'code', violation ? fieldText(violation) : connectErrorText(error));
	}
	return error;
}

/**
 * Отказ ядра в удалении учётной записи (Р287) → ошибка Fluxer: свои сообщества — `USER_OWNS_GUILDS`
 * (Fluxer и сам предупреждает до запроса), последний администратор — сообщение ядра; неверный пароль —
 * у поля `password`.
 */
function deletionError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	if (error.code === Code.PermissionDenied) return invalidForm(request, 'password', 'Неверный пароль');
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
	if (error.code === Code.PermissionDenied) return invalidForm(request, 'password', 'Неверный пароль');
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

/** Профиля сверх имён у KitsuLAN нет (Р58): пустой, как у нового пользователя Fluxer. */
const EMPTY_PROFILE: ProfileWire['user_profile'] = {
	bio: null,
	pronouns: null,
	banner: null,
	banner_color: null,
	accent_color: null,
};

export const ACCOUNT_ROUTES: ReadonlyArray<Route> = [
	/** Своя учётная запись: Fluxer спрашивает её при входе и переключении учётных записей. */
	route('GET', '/users/@me', async (request) => {
		const account = (await request.api.identity.getAccount({}, {signal: request.signal})).account;
		return selfUser(
			presentUser(request, account?.user),
			account?.passwordChangedAtMs,
			account?.totpEnabled,
			account?.about,
		);
	}),

	/**
	 * Имя пользователя (`username`), отображаемое (`global_name`), аватар и баннер (Р22). Остального (о себе…)
	 * у KitsuLAN нет, его редакторы спрятаны (`Capabilities`); пришло — 501 на весь запрос. Новое Fluxer
	 * получит и событием `UserUpdated`.
	 */
	route('PATCH', '/users/@me', async (request) => {
		const body = bodyOf(request);
		const unknown = Object.keys(body).filter((key) => !PROFILE_FIELDS.has(key));
		if (unknown.length > 0) throw notSupported(request, unknown);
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
		// Картинки — сначала в Kitsunebi, потом ядру одним изменением профиля вместе с именами.
		const avatar = await imageField(request, 'avatar', ProfileImageKind.AVATAR);
		const banner = await imageField(request, 'banner', ProfileImageKind.BANNER);
		const response = await request.api.identity
			.updateProfile(
				{
					...(username !== undefined && {username}),
					...(name !== undefined && {displayName: name ?? ''}),
					...(avatar !== undefined && {avatarBlake3: avatar}),
					...(banner !== undefined && {bannerBlake3: banner}),
					...(bio !== undefined && {bio}),
					...(pronouns !== undefined && {pronouns}),
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw profileError(request, error);
			});
		// Ответ несёт свои «о себе» и местоимения (Р293): форма профиля берёт их отсюда.
		return {
			...selfUpdate(presentUser(request, response.user)),
			bio: response.about?.bio || null,
			pronouns: response.about?.pronouns || null,
		};
	}),

	/**
	 * Смена пароля. Сессии остальных устройств гаснут, эта остаётся: Fluxer получает тот же токен
	 * и id своего устройства.
	 */
	route('POST', '/users/@me/password', async (request) => {
		const password = currentPassword(request);
		const next = bodyOf(request).new_password;
		if (typeof next !== 'string') throw invalidForm(request, 'new_password', 'Нужен новый пароль');
		await request.api.identity
			.changePassword(
				{confirmation: {case: 'currentPassword', value: password}, newPassword: next},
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
		const password = currentPassword(request);
		const response = await request.api.identity
			.regenerateRecoveryCodes({confirmation: {case: 'password', value: password}}, {signal: request.signal})
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		return {codes: response.recoveryCodes};
	}),

	/**
	 * Включить вход с кодом из приложения (Ш5.5а, П8, П9): секрет создал экран Fluxer, ядро проверяет его и
	 * первый код; ответ — новые коды восстановления, Fluxer сразу их показывает.
	 */
	route('POST', '/users/@me/mfa/totp/enable', async (request) => {
		const password = currentPassword(request);
		const response = await request.api.identity
			.enableTotp(
				{
					secret: text(request, 'secret'),
					code: text(request, 'code'),
					confirmation: {case: 'password', value: password},
				},
				{signal: request.signal},
			)
			.catch((error: unknown) => {
				throw totpError(request, error);
			});
		return backupCodes(response.recoveryCodes);
	}),

	/**
	 * Удалить свою учётную запись (Р92, Р287): после пароля — через срок надгробие, все сессии гаснут; вход
	 * до срока отменяет удаление. Fluxer после ответа уходит на страницу входа.
	 */
	route('POST', '/users/@me/delete', async (request) => {
		const password = currentPassword(request);
		const response = await request.api.identity
			.deleteAccount({confirmation: {case: 'password', value: password}}, {signal: request.signal})
			.catch((error: unknown) => {
				throw deletionError(request, error);
			});
		return {pending_deletion_at: isoFromMs(response.deletionAtMs)};
	}),

	/** Выключить — кодом из приложения или своим кодом восстановления (П10). */
	route('POST', '/users/@me/mfa/totp/disable', async (request) => {
		await request.api.identity
			.disableTotp({code: text(request, 'code')}, {signal: request.signal})
			.catch((error: unknown) => {
				throw totpError(request, error);
			});
		return undefined;
	}),

	/**
	 * Резервные коды Fluxer — это коды восстановления ядра. Показать прежние нельзя: в ядре только их хеши;
	 * новые — после пароля.
	 */
	route('POST', '/users/@me/mfa/backup-codes', async (request) => {
		if (bodyOf(request).regenerate !== true) {
			throw invalidForm(request, 'regenerate', 'Коды восстановления показываются один раз — создайте новые');
		}
		const password = currentPassword(request);
		const response = await request.api.identity
			.regenerateRecoveryCodes({confirmation: {case: 'password', value: password}}, {signal: request.signal})
			.catch((error: unknown) => {
				throw passwordError(request, error);
			});
		return backupCodes(response.recoveryCodes);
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
	 * участников, кроме себя, ядро в `Synced` не шлёт (Р21). Друзей и привязок у KitsuLAN нет.
	 * «О себе» и местоимения (Р293) — у ядра (`GetUserProfile`); не отдало — пусто.
	 */
	route('GET', '/users/:user_id/profile', async (request) => {
		const context = requireGateway(request).translateContext();
		const userId = request.params.user_id === '@me' ? context.selfId : snowflake(request.params.user_id);
		const user = context.user(userId);
		if (user === undefined) {
			throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_USER, 'Пользователь не найден');
		}
		const card = userCard(user);
		const about = await request.api.identity
			.getUserProfile({userId}, {signal: request.signal})
			.then((response) => response.about)
			.catch(() => undefined);
		const guildId = snowflake(request.query.get('guild_id') ?? '');
		const member = guildId !== 0n ? context.member(guildId, userId) : undefined;
		const mutualGuilds = userId === context.selfId ? [] : context.memberGuildIds(userId);
		const profile: ProfileWire = {
			user: userId === context.selfId ? selfUpdate(user) : card,
			// Баннер — картинка профиля в Kitsunebi (30.11); остального профиля у KitsuLAN нет.
			user_profile: {
				...EMPTY_PROFILE,
				banner: userBanner(user),
				bio: about?.bio || null,
				pronouns: about?.pronouns || null,
			},
			timezone_offset: null,
			...(member !== undefined && {guild_member: guildMember(member, card)}),
			profile_badges: [],
			mutual_friends: [],
			mutual_guilds: mutualGuilds.map((guild) => ({
				id: id(guild),
				nick: context.member(guild, userId)?.nickname || null,
			})),
			connected_accounts: [],
		};
		return profile;
	}),
];
