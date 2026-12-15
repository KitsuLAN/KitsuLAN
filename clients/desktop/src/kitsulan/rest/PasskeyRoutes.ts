// SPDX-License-Identifier: AGPL-3.0-or-later
// Passkey (Ш5.5, Р29, Р315): экраны Fluxer → команды ядра. Вход без имени пользователя, свои ключи
// (добавить, переименовать, удалить) и подтверждение действий ключом в окне sudo Fluxer. Байты WebAuthn
// Fluxer передаёт и ждёт в base64url (`@simplewebauthn/browser`), ядро — байтами.

import {loginToken} from '@app/kitsulan/auth/Reactivate';
import WebAuthnCredentials from '@app/features/user/state/WebAuthnCredentials';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';
import {currentPasskeys} from '@app/kitsulan/instance/InstancePasskeys';
import {clientInfo, deviceName, id, snowflake, userPartial} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, route, toHttpError} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import type {MessageInitShape} from '@bufbuild/protobuf';
import type {PasskeyAssertionSchema, PasskeyRequestOptions} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {
	type AuthenticationResponseJSON,
	base64URLStringToBuffer,
	bufferToBase64URLString,
	type PublicKeyCredentialCreationOptionsJSON,
	type PublicKeyCredentialRequestOptionsJSON,
	type RegistrationResponseJSON,
} from '@simplewebauthn/browser';

type Body = Readonly<Record<string, unknown>>;
type PasskeyAssertionInit = MessageInitShape<typeof PasskeyAssertionSchema>;

const bodyOf = (request: BridgeRequest): Body => (request.body ?? {}) as Body;

const b64 = (bytes: Uint8Array): string => bufferToBase64URLString(bytes.slice().buffer);
const bytes = (value: unknown): Uint8Array =>
	typeof value === 'string' && value !== '' ? new Uint8Array(base64URLStringToBuffer(value)) : new Uint8Array();

/** Алгоритмы ключа, которые проверяет ядро (`wax_`): ES256, EdDSA, RS256. */
const KEY_ALGORITHMS = [-7, -8, -257];

export function requestOptions(options: PasskeyRequestOptions | undefined): PublicKeyCredentialRequestOptionsJSON {
	return {
		challenge: b64(options?.challenge ?? new Uint8Array()),
		rpId: options?.rpId,
		timeout: options?.timeoutMs,
		userVerification: 'required',
		allowCredentials: (options?.allowCredentialIds ?? []).map((credential) => ({id: b64(credential), type: 'public-key'})),
	};
}

/** Ответ ключа Fluxer (`AuthenticationResponseJSON`) и его вызов → `PasskeyAssertion`. */
export function assertion(response: AuthenticationResponseJSON | undefined, challenge: unknown): PasskeyAssertionInit {
	return {
		challenge: bytes(challenge),
		credentialId: bytes(response?.rawId ?? response?.id),
		clientDataJson: bytes(response?.response.clientDataJSON),
		authenticatorData: bytes(response?.response.authenticatorData),
		signature: bytes(response?.response.signature),
		userHandle: bytes(response?.response.userHandle),
	};
}

type PasswordCase = 'password' | 'currentPassword';

/**
 * Подтверждение действия из окна sudo Fluxer (Ш5.5): ответ своего ключа (`mfa_method: webauthn`) или
 * пароль — в `oneof confirmation` команды (`passwordCase` — имя поля пароля в ней). Нет ни того ни
 * другого — 403 `SUDO_MODE_REQUIRED`: Fluxer спросит и повторит запрос; ключ он предложит, когда они на
 * инстансе есть и у человека есть хоть один.
 */
export function confirmation<Case extends PasswordCase = 'password'>(
	request: BridgeRequest,
	passwordCase: Case = 'password' as Case,
): {case: Case; value: string} | {case: 'passkey'; value: PasskeyAssertionInit} {
	const body = bodyOf(request);
	if (body.mfa_method === 'webauthn' && body.webauthn_response !== undefined) {
		return {
			case: 'passkey',
			value: assertion(body.webauthn_response as AuthenticationResponseJSON, body.webauthn_challenge),
		};
	}
	if (typeof body.password === 'string' && body.password.length > 0) return {case: passwordCase, value: body.password};
	const error = fluxerError(request.method, request.path, 403, APIErrorCodes.SUDO_MODE_REQUIRED, 'Нужно подтверждение');
	const webauthn = currentPasskeys() && WebAuthnCredentials.credentials.length > 0;
	Object.assign(error.body as object, {
		methods: {password: true, totp: false, webauthn, backup_codes: false, email_code: false},
	});
	throw error;
}

/**
 * Не подошло подтверждение — ошибка у поля окна sudo: ключ — `webauthn_response`, пароль — `password`;
 * иначе — как пришла.
 */
export function confirmationError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError) || error.code !== Code.PermissionDenied) return error;
	const violation = kitsulanError(error)?.fieldViolations[0];
	const field = violation?.field === 'passkey' ? 'webauthn_response' : 'password';
	const message = violation ? fieldText(violation) : connectErrorText(error);
	return fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, message, [{path: field, message}]);
}

export const PASSKEY_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/auth/login/mfa/webauthn/authentication-options', async (request) => {
		const {ticket} = bodyOf(request);
		if (typeof ticket !== 'string' || !ticket) throw new Error('Missing login ticket');
		const {options} = await request.api.identity.getPasskeyLoginOptions({ticket}, {signal: request.signal});
		return requestOptions(options);
	}),
	route('POST', '/auth/login/mfa/webauthn', async (request) => {
		const payload = bodyOf(request);
		const response = await request.api.identity.loginSecondFactor({
			ticket: String(payload.ticket ?? ''),
			passkey: assertion(payload.response as AuthenticationResponseJSON, payload.challenge),
		}, {signal: request.signal});
		return {
			token: await loginToken(request.api.identity, response.session, request.signal),
			user_id: id(response.user?.userId ?? 0n),
			user: userPartial(response.user),
		};
	}),

	/** Вход без имени пользователя: браузер предложит ключи инстанса. */
	route('POST', '/auth/webauthn/authentication-options', async ({api}) => {
		const {options} = await api.identity.getPasskeyLoginOptions({});
		return requestOptions(options);
	}),

	route('POST', '/auth/webauthn/authenticate', async ({api, body}) => {
		const payload = (body ?? {}) as Body;
		const response = await api.identity.loginWithPasskey({
			assertion: assertion(payload.response as AuthenticationResponseJSON, payload.challenge),
			deviceName: deviceName(),
			client: clientInfo(),
		});
		return {
			token: await loginToken(api.identity, response.session),
			user_id: id(response.user?.userId ?? 0n),
			user: userPartial(response.user),
		};
	}),

	/** Варианты нового ключа: подтверждения не нужно — оно у самой регистрации. */
	route('POST', '/users/@me/mfa/webauthn/credentials/registration-options', async ({api}) => {
		const options = await api.identity.getPasskeyRegistrationOptions({});
		const json: PublicKeyCredentialCreationOptionsJSON = {
			challenge: b64(options.challenge),
			rp: {id: options.rpId, name: options.rpName},
			user: {id: b64(options.userHandle), name: options.userName, displayName: options.userDisplayName},
			pubKeyCredParams: KEY_ALGORITHMS.map((alg) => ({type: 'public-key', alg})),
			timeout: options.timeoutMs,
			attestation: 'none',
			authenticatorSelection: {residentKey: 'required', requireResidentKey: true, userVerification: 'required'},
			excludeCredentials: options.excludeCredentialIds.map((credential) => ({id: b64(credential), type: 'public-key'})),
		};
		return json;
	}),

	route('POST', '/users/@me/mfa/webauthn/credentials', async (request) => {
		const body = bodyOf(request);
		const response = body.response as RegistrationResponseJSON | undefined;
		const confirm = confirmation(request);
		await request.api.identity
			.registerPasskey({
				challenge: bytes(body.challenge),
				clientDataJson: bytes(response?.response.clientDataJSON),
				attestationObject: bytes(response?.response.attestationObject),
				label: typeof body.name === 'string' ? body.name : '',
				confirmation: confirm,
			})
			.catch((error: unknown) => {
				throw toHttpError(request.method, request.path, confirmationError(request, error));
			});
		return undefined;
	}),

	route('PATCH', '/users/@me/mfa/webauthn/credentials/:credential_id', async ({api, params, body}) => {
		const name = ((body ?? {}) as Body).name;
		await api.identity.renamePasskey({
			credentialId: snowflake(params.credential_id),
			label: typeof name === 'string' ? name : '',
		});
		return undefined;
	}),

	route('DELETE', '/users/@me/mfa/webauthn/credentials/:credential_id', async (request) => {
		const confirm = confirmation(request);
		await request.api.identity
			.deletePasskey({credentialId: snowflake(request.params.credential_id), confirmation: confirm})
			.catch((error: unknown) => {
				throw toHttpError(request.method, request.path, confirmationError(request, error));
			});
		return undefined;
	}),

	/** Окно sudo Fluxer спрашивает ключ: вызов только для своих ключей. */
	route('POST', '/users/@me/sudo/webauthn/authentication-options', async ({api}) => {
		const {options} = await api.identity.getPasskeyConfirmOptions({});
		return requestOptions(options);
	}),
];
