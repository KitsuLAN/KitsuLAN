// SPDX-License-Identifier: AGPL-3.0-or-later
// Вход, регистрация, выход: REST Fluxer → IdentityService (Ш5.2а).

import {loginToken} from '@app/kitsulan/auth/Reactivate';
import {askEmailCode} from '@app/kitsulan/auth/Email';
import {HttpError} from '@app/features/platform/types/EndpointError';
import {clientInfo, deviceName, id, userPartial} from '@app/kitsulan/rest/Convert';
import {type Route, route, toHttpError} from '@app/kitsulan/rest/RestBridge';
import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {ClientKind} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {LoginHandoffStatus} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {ValidationErrorCodes} from '@fluxer/constants/src/ValidationErrorCodes';
import type {GuildEntryResult} from '@fluxer/schema/src/domains/user/AccountSchemas';
import {connectErrorText} from '@app/kitsulan/ErrorTexts';

type Body = Record<string, unknown>;
const text = (body: unknown, key: string): string => {
	const value = (body as Body | null)?.[key];
	return typeof value === 'string' ? value : '';
};

/**
 * Второй шаг входа (Ш5.5а): ответ Fluxer `mfa` с билетом ядра. Подходит код из приложения или свой
 * код восстановления (П10) — у Fluxer это одно поле `code`; passkey — позже (Р29).
 */
const SECOND_FACTOR_CHALLENGE = {mfa: true, totp: true, webauthn: false, backup_codes: true};

/**
 * Сообщество инвайта для ответа регистрации — `entry` Fluxer: ядро само делает новичка участником
 * (Р28), а форма по `entry` открывает это сообщество. Превью не далось — `null`, тогда главная.
 */
async function inviteEntry(api: KitsulanApi, code: string): Promise<GuildEntryResult | null> {
	if (!code) return null;
	try {
		const response = await api.guild.getInvite({code});
		const guildId = response.invite?.guildId ?? 0n;
		return guildId === 0n ? null : {guild_id: id(guildId), mode: 'member'};
	} catch {
		return null;
	}
}

/**
 * Вход с другого устройства (Ш5.5, Р29): экраны «handoff» Fluxer. Новое устройство просит вход и
 * опрашивает с секретом — без сессии; подтверждающее смотрит сведения, подтверждает или отклоняет —
 * токеном выбранной на экране учётной записи (заголовок, `RestBridge`).
 */
const HANDOFF_STATUS: Record<LoginHandoffStatus, string> = {
	[LoginHandoffStatus.UNSPECIFIED]: 'pending',
	[LoginHandoffStatus.PENDING]: 'pending',
	[LoginHandoffStatus.APPROVED]: 'completed',
	[LoginHandoffStatus.DENIED]: 'denied',
	[LoginHandoffStatus.EXPIRED]: 'expired',
};

const HANDOFF_DEVICE: Partial<Record<ClientKind, 'mobile' | 'desktop'>> = {
	[ClientKind.MOBILE]: 'mobile',
	[ClientKind.DESKTOP]: 'desktop',
};

const HANDOFF_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/auth/handoff/initiate', async ({api}) => {
		const response = await api.identity.startLoginHandoff({deviceName: deviceName(), client: clientInfo()});
		return {
			code: response.code,
			expires_at: new Date(Number(response.expiresAtMs)).toISOString(),
			poll_secret: response.pollSecret,
			return_method: 'code',
		};
	}),

	route('POST', '/auth/handoff/:code/status', async ({api, params, body}) => {
		const response = await api.identity.pollLoginHandoff({code: params.code, pollSecret: text(body, 'poll_secret')});
		if (response.status !== LoginHandoffStatus.APPROVED) return {status: HANDOFF_STATUS[response.status]};
		return {
			status: 'completed',
			token: await loginToken(api.identity, response.session),
			user_id: id(response.user?.userId ?? 0n),
			user: userPartial(response.user),
		};
	}),

	// Сведения: имя устройства — строкой «Платформа», адрес — строкой «Откуда» (`HandoffApprovalFlow`);
	// кода нет или срок вышел — `expired`, так экран Fluxer и ждёт.
	route('GET', '/auth/handoff/:code/info', async ({api, params}) => {
		try {
			const info = await api.identity.getLoginHandoff({code: params.code});
			return {
				status: 'pending',
				client_info: {
					platform: info.deviceName || null,
					// Заголовок страницы: приложение для телефона, для компьютера или просто приложение (браузер).
					device: HANDOFF_DEVICE[info.client?.kind ?? ClientKind.UNSPECIFIED],
					address: info.remoteIp || null,
				},
				return_method: 'code',
			};
		} catch (error) {
			if (error instanceof ConnectError && error.code === Code.NotFound) return {status: 'expired'};
			throw error;
		}
	}),

	route('POST', '/auth/handoff/complete', async ({api, body}) => {
		await api.identity.approveLoginHandoff({code: text(body, 'code')});
		return undefined;
	}),

	route('POST', '/auth/handoff/:code/deny', async ({api, params}) => {
		await api.identity.denyLoginHandoff({code: params.code});
		return undefined;
	}),
];

export const AUTH_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/auth/login', async ({body, api, method, path, signal}) => {
	try {
		const request = {
			username: text(body, 'login') || text(body, 'email'),
			password: text(body, 'password'),
			deviceName: deviceName(),
			client: clientInfo(),
		};
		let response = await api.identity.login(request, {signal});
		if (response.emailCodeRequired) {
			const emailCode = await askEmailCode(signal);
			if (!emailCode) throw new ConnectError('Cancelled', Code.Canceled);
			response = await api.identity.login({...request, emailCode}, {signal});
		}
		if (response.secondFactor !== undefined) {
			return {
				...SECOND_FACTOR_CHALLENGE,
				ticket: response.secondFactor.ticket,
				allowed_methods: ['totp', 'backup_codes'],
			};
		}
		return {token: await loginToken(api.identity, response.session, signal), user_id: id(response.user?.userId ?? 0n), user: userPartial(response.user)};
	} catch (error) {
		// Неверное имя пользователя или пароль — ошибка у полей формы, как у Fluxer.
		if (error instanceof ConnectError && error.code === Code.Unauthenticated) {
			const message = 'Неверное имя или пароль';
			const code = ValidationErrorCodes.INVALID_LOGIN_OR_PASSWORD;
			throw Object.assign(new HttpError({method, path, status: 400, body: {
				code: 'INVALID_FORM_BODY',
				message,
				errors: [{path: 'login', code, message}, {path: 'password', code, message}],
			}}));
		}
		throw toHttpError(method, path, error);
	}
}),

	/** Код из приложения или код восстановления по билету `/auth/login` (Ш5.5а). */
	route('POST', '/auth/login/mfa/totp', async ({body, api, method, path}) => {
		try {
			const response = await api.identity.loginSecondFactor({ticket: text(body, 'ticket'), code: text(body, 'code')});
			return {
				token: await loginToken(api.identity, response.session),
				user_id: id(response.user?.userId ?? 0n),
				user: userPartial(response.user),
			};
		} catch (error) {
			// Неверный код или билет истёк — ошибка у поля кода: так её показывает экран Fluxer.
			if (error instanceof ConnectError && error.code === Code.Unauthenticated) {
				const message = connectErrorText(error);
				throw new HttpError({
					method,
					path,
					status: 400,
					body: {code: 'INVALID_FORM_BODY', message, errors: [{path: 'code', message}]},
				});
			}
			throw toHttpError(method, path, error);
		}
	}),

	route('POST', '/auth/register', async ({body, api}) => {
	const registrationUrlCode = text(body, 'registration_url_code');
	const inviteCode = text(body, 'invite_code');
	// Сообщество узнаём до регистрации: она может потратить последнее использование инвайта.
	const entry = registrationUrlCode ? null : await inviteEntry(api, inviteCode);
	const response = await api.identity.register({
		username: text(body, 'username'),
		displayName: text(body, 'global_name'),
		password: text(body, 'password'),
		// Приглашение на инстанс (регистрационная ссылка) или инвайт гильдии — ядру всё равно.
		instanceInvite: registrationUrlCode || inviteCode,
		deviceName: deviceName(),
		client: clientInfo(),
	});
	return {
		token: response.session?.token ?? '',
		user_id: id(response.user?.userId ?? 0n),
		user: userPartial(response.user),
		recovery_codes: response.recoveryCodes,
		entry,
	};
}),

	route('POST', '/auth/logout', async ({api}) => {
	await api.identity.logout({});
	return undefined;
}),

	...HANDOFF_ROUTES,
];
