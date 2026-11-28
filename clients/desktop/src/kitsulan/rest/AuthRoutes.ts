// SPDX-License-Identifier: AGPL-3.0-or-later
// Вход, регистрация, выход: REST Fluxer → IdentityService (Ш5.2а).

import {HttpError} from '@app/features/platform/types/EndpointError';
import {clientInfo, deviceName, id, userPartial} from '@app/kitsulan/rest/Convert';
import {type Route, route, toHttpError} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {ValidationErrorCodes} from '@fluxer/constants/src/ValidationErrorCodes';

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

export const AUTH_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/auth/login', async ({body, api, method, path}) => {
	try {
		const response = await api.identity.login({
			username: text(body, 'login') || text(body, 'email'),
			password: text(body, 'password'),
			deviceName: deviceName(),
			client: clientInfo(),
		});
		if (response.secondFactor !== undefined) {
			return {
				...SECOND_FACTOR_CHALLENGE,
				ticket: response.secondFactor.ticket,
				allowed_methods: ['totp', 'backup_codes'],
			};
		}
		return {token: response.session?.token ?? '', user_id: id(response.user?.userId ?? 0n), user: userPartial(response.user)};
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
				token: response.session?.token ?? '',
				user_id: id(response.user?.userId ?? 0n),
				user: userPartial(response.user),
			};
		} catch (error) {
			// Неверный код или билет истёк — ошибка у поля кода: так её показывает экран Fluxer.
			if (error instanceof ConnectError && error.code === Code.Unauthenticated) {
				const message = kitsulanError(error)?.message || error.rawMessage;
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
	const response = await api.identity.register({
		username: text(body, 'username'),
		displayName: text(body, 'global_name'),
		password: text(body, 'password'),
		// Приглашение на инстанс (регистрационная ссылка) или инвайт гильдии — ядру всё равно.
		instanceInvite: text(body, 'registration_url_code') || text(body, 'invite_code'),
		deviceName: deviceName(),
		client: clientInfo(),
	});
	return {
		token: response.session?.token ?? '',
		user_id: id(response.user?.userId ?? 0n),
		user: userPartial(response.user),
		recovery_codes: response.recoveryCodes,
	};
}),

	route('POST', '/auth/logout', async ({api}) => {
	await api.identity.logout({});
	return undefined;
}),
];
