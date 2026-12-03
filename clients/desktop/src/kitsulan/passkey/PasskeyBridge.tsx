// SPDX-License-Identifier: AGPL-3.0-or-later
// Мост WebAuthn в окне аккаунта приложения Tauri (Р315, Р331, Р334). В окне ключа нет: его спрашивает
// браузер на странице сервера `/passkey`. Два пути ответа, кто первый:
//
// - локальный (Р331): системный браузер этого компьютера, ответ — через оболочку (`ShellPasskeys`,
//   команда `passkey_ceremony`);
// - через ядро (Р334): «На другом устройстве» — QR, код и короткая ссылка `/d/<код>` (Р340), ядро ведёт
//   с неё на страницу `/passkey?relay=<код>` на телефоне или другом компьютере; ответ приложение
//   забирает опросом (`StartPasskeyRelay`, `PollPasskeyRelay`).
//
// Экранам Fluxer мост отдаёт тот же JSON, что `@simplewebauthn/browser`, и те же имена ошибок, — вход,
// окно подтверждения и свои ключи работают без правок. Пока ответа нет, окно показывает «Завершите в
// браузере».

import * as Modal from '@app/features/app/components/dialogs/Modal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {QRCodeCanvas} from '@app/features/ui/components/QRCodeCanvas';
import {CopyLinkField} from '@app/kitsulan/auth/CopyLinkField';
import {codeLink} from '@app/kitsulan/links/ShortLinks';
import styles from '@app/kitsulan/passkey/PasskeyBridge.module.css';
import {clientInfo, deviceName} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {MessageInitShape} from '@bufbuild/protobuf';
import type {
	PasskeyAssertion,
	PasskeyAttestation,
	StartPasskeyRelayRequestSchema,
} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {PasskeyRelayStatus} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {
	type AuthenticationResponseJSON,
	base64URLStringToBuffer,
	bufferToBase64URLString,
	type PublicKeyCredentialCreationOptionsJSON,
	type PublicKeyCredentialRequestOptionsJSON,
	type RegistrationResponseJSON,
} from '@simplewebauthn/browser';
import {useState} from 'react';

const MODAL_KEY = 'kitsulan-passkey-bridge';
const TITLE = msg`Finish in your browser`;
const DESCRIPTION = msg`KitsuLAN opened the passkey page of your server in the browser. Use your passkey there, and the app will continue on its own.`;
const OPEN_AGAIN = msg`Open again`;
const CANCEL = msg`Cancel`;
const OTHER_DEVICE = msg`On another device`;
const RELAY_HINT = msg`Scan the QR code or open the link on a device that has your passkey — a phone or another computer.`;
const RELAY_EXPIRED = msg`The code has expired.`;
const RELAY_NEW_CODE = msg`New code`;
const RELAY_FAILED = msg`Couldn't get a code: {error}`;
const RELAY_LINK = msg({
	message: 'Or open this link on that device:',
	comment:
		'Label above a read-only field with a link and a Copy button next to it. The link opens the passkey page of the server with the code already filled in.',
});

type Kind = 'get' | 'create';

/** Что показывает окно о пути через ядро. */
type RelayView =
	| {readonly phase: 'idle'}
	| {readonly phase: 'starting'}
	| {readonly phase: 'waiting'; readonly code: string; readonly link: string}
	| {readonly phase: 'expired'}
	| {readonly phase: 'failed'; readonly error: string};

interface WaitingModalProps {
	readonly onReopen: () => void;
	readonly onCancel: () => void;
	/** Начать путь через ядро; `update` — что показывать дальше. */
	readonly onOtherDevice: (update: (view: RelayView) => void) => void;
}

/** Код группами по шесть, как у входа с другого устройства. */
const grouped = (code: string): string => code.replace(/(.{6})(?=.)/g, '$1 ');

function WaitingModal({onReopen, onCancel, onOtherDevice}: WaitingModalProps) {
	const {i18n} = useLingui();
	const [relay, setRelay] = useState<RelayView>({phase: 'idle'});
	const otherDevice = () => onOtherDevice(setRelay);
	return (
		<Modal.Root size="small" centered onClose={onCancel}>
			<Modal.Header title={i18n._(TITLE)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
					{relay.phase === 'waiting' && (
						<div className={styles.relay} data-flx="kitsulan.passkey.relay">
							<Modal.Description>{i18n._(RELAY_HINT)}</Modal.Description>
							<QRCodeCanvas data={relay.link} size={160} />
							<span className={styles.code}>{grouped(relay.code)}</span>
							<CopyLinkField label={i18n._(RELAY_LINK)} link={relay.link} />
						</div>
					)}
					{relay.phase === 'expired' && <Modal.Description>{i18n._(RELAY_EXPIRED)}</Modal.Description>}
					{relay.phase === 'failed' && (
						<Modal.Description>{i18n._(RELAY_FAILED, {error: relay.error})}</Modal.Description>
					)}
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={onCancel}>
					{i18n._(CANCEL)}
				</Button>
				{relay.phase !== 'waiting' && (
					<Button variant="secondary" disabled={relay.phase === 'starting'} onClick={otherDevice}>
						{i18n._(relay.phase === 'expired' || relay.phase === 'failed' ? RELAY_NEW_CODE : OTHER_DEVICE)}
					</Button>
				)}
				<Button onClick={onReopen}>{i18n._(OPEN_AGAIN)}</Button>
			</Modal.Footer>
		</Modal.Root>
	);
}

/**
 * Адрес страницы ключа. Ключ привязан к имени сервера (`rpId`): если инстанс открыт по нему — его
 * страница, иначе — само имя по https (инстанс открыли по другому адресу, а ключи живут на имени).
 */
function pageUrl(rpId: string | undefined): string | null {
	const api = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint;
	if (!api) return null;
	try {
		const instance = new URL(api);
		const rp = rpId?.toLowerCase();
		const onName = rp === undefined || rp === '' || instance.hostname.toLowerCase() === rp;
		return `${onName ? instance.origin : `https://${rp}`}/passkey`;
	} catch {
		return null;
	}
}

/** Ошибка с именем, как у WebAuthn: по имени Fluxer выбирает текст. */
function named(name: string, message: string): Error {
	return Object.assign(new Error(message), {name});
}

/** Код ошибки моста → ошибка WebAuthn: отмена и истёкший срок — `NotAllowedError`, как у браузера. */
function bridgeError(code: string): Error {
	if (code === 'cancelled' || code === 'expired') return named('NotAllowedError', `passkey bridge: ${code}`);
	return named('UnknownError', `passkey bridge: ${code}`);
}

// --- Через ядро (Р334) ---

const bytes = (value: string | undefined): Uint8Array =>
	value ? new Uint8Array(base64URLStringToBuffer(value)) : new Uint8Array();
const b64 = (value: Uint8Array): string => bufferToBase64URLString(value.slice().buffer);

type RelayOptions = MessageInitShape<typeof StartPasskeyRelayRequestSchema>['options'];

/** Варианты JSON `@simplewebauthn/browser` → `oneof options` просьбы. */
function relayOptions(kind: Kind, options: unknown): RelayOptions {
	if (kind === 'create') {
		const create = options as PublicKeyCredentialCreationOptionsJSON;
		return {
			case: 'creation',
			value: {
				challenge: bytes(create.challenge),
				rpId: create.rp.id ?? '',
				rpName: create.rp.name,
				userHandle: bytes(create.user.id),
				userName: create.user.name,
				userDisplayName: create.user.displayName,
				timeoutMs: create.timeout ?? 0,
				excludeCredentialIds: (create.excludeCredentials ?? []).map((credential) => bytes(credential.id)),
			},
		};
	}
	const get = options as PublicKeyCredentialRequestOptionsJSON;
	return {
		case: 'request',
		value: {
			challenge: bytes(get.challenge),
			rpId: get.rpId ?? '',
			timeoutMs: get.timeout ?? 0,
			allowCredentialIds: (get.allowCredentials ?? []).map((credential) => bytes(credential.id)),
		},
	};
}

/** Ответ ключа из ядра → JSON `@simplewebauthn/browser`. */
function assertionJson(assertion: PasskeyAssertion): AuthenticationResponseJSON {
	const id = b64(assertion.credentialId);
	return {
		id,
		rawId: id,
		type: 'public-key',
		clientExtensionResults: {},
		response: {
			clientDataJSON: b64(assertion.clientDataJson),
			authenticatorData: b64(assertion.authenticatorData),
			signature: b64(assertion.signature),
			userHandle: assertion.userHandle.length > 0 ? b64(assertion.userHandle) : undefined,
		},
	};
}

function attestationJson(attestation: PasskeyAttestation): RegistrationResponseJSON {
	const id = b64(attestation.credentialId);
	return {
		id,
		rawId: id,
		type: 'public-key',
		clientExtensionResults: {},
		response: {
			clientDataJSON: b64(attestation.clientDataJson),
			attestationObject: b64(attestation.attestationObject),
			transports: attestation.transports as RegistrationResponseJSON['response']['transports'],
		},
	};
}

const POLL_MS = 2000;

/**
 * Путь через ядро: просьба, опрос раз в 2 секунды. Ответ — `onAnswer` с JSON ключа; срок или отказ —
 * в `update`. Возвращает остановку (отменяет просьбу, если ответа ещё нет).
 */
function startRelay(
	kind: Kind,
	options: unknown,
	page: string,
	update: (view: RelayView) => void,
	onAnswer: (response: unknown) => void,
): () => void {
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint);
	let stopped = false;
	let timer: ReturnType<typeof setTimeout> | undefined;
	let started: {code: string; pollSecret: string} | null = null;

	const poll = async () => {
		if (stopped || started === null) return;
		try {
			const reply = await api.identity.pollPasskeyRelay(started);
			if (stopped) return;
			if (reply.status === PasskeyRelayStatus.DONE) {
				stopped = true;
				const answer = reply.response;
				if (answer.case === 'assertion') onAnswer(assertionJson(answer.value));
				else if (answer.case === 'attestation') onAnswer(attestationJson(answer.value));
				return;
			}
			if (reply.status !== PasskeyRelayStatus.PENDING) {
				started = null;
				update({phase: 'expired'});
				return;
			}
		} catch {
			// Сеть моргнула — следующий опрос.
		}
		timer = setTimeout(poll, POLL_MS);
	};

	update({phase: 'starting'});
	api.identity
		.startPasskeyRelay({options: relayOptions(kind, options), deviceName: deviceName(), client: clientInfo()})
		.then(
			(reply) => {
				if (stopped) {
					void api.identity.cancelPasskeyRelay({code: reply.code, pollSecret: reply.pollSecret}).catch(() => {});
					return;
				}
				started = {code: reply.code, pollSecret: reply.pollSecret};
				update({phase: 'waiting', code: reply.code, link: codeLink(page, reply.code)});
				timer = setTimeout(poll, POLL_MS);
			},
			(error: unknown) => {
				if (!stopped) update({phase: 'failed', error: error instanceof Error ? error.message : String(error)});
			},
		);

	return () => {
		if (timer !== undefined) clearTimeout(timer);
		const pending = stopped ? null : started;
		stopped = true;
		if (pending !== null) void api.identity.cancelPasskeyRelay(pending).catch(() => {});
	};
}

let sequence = 0;

function ceremony(kind: Kind, options: unknown, rpId: string | undefined): Promise<unknown> {
	const page = pageUrl(rpId);
	if (page === null) return Promise.reject(named('NotSupportedError', 'passkey bridge: no instance'));
	const id = `${Date.now().toString(36)}-${++sequence}`;
	return new Promise((resolve, reject) => {
		let settled = false;
		let stopRelay = () => {};
		// Первый ответ решает: окно закрывается, второй путь отменяется.
		const settle = (finish: () => void, cancelLocal: boolean) => {
			if (settled) return;
			settled = true;
			stopShell();
			stopRelay();
			if (cancelLocal) postToShell({type: 'passkey-cancel', id});
			ModalCommands.popWithKey(MODAL_KEY);
			finish();
		};
		const stopShell = onShellMessage((message) => {
			if (message.type !== 'passkey-result' || message.id !== id) return;
			const response = message.response;
			if (message.error !== null) settle(() => reject(bridgeError(message.error ?? 'io')), false);
			else if (typeof response === 'object' && response !== null && 'response' in response)
				settle(() => resolve(response), false);
			else settle(() => reject(bridgeError('bad_answer')), false);
		});
		const otherDevice = (update: (view: RelayView) => void) => {
			stopRelay();
			stopRelay = startRelay(kind, options, page, update, (response) => settle(() => resolve(response), true));
		};
		ModalCommands.popWithKey(MODAL_KEY);
		ModalCommands.pushWithKey(
			modal(() => (
				<WaitingModal
					onReopen={() => postToShell({type: 'passkey-reopen', id})}
					onCancel={() => settle(() => reject(bridgeError('cancelled')), true)}
					onOtherDevice={otherDevice}
				/>
			)),
			MODAL_KEY,
		);
		postToShell({type: 'passkey', id, page, kind, options});
	});
}

/** `navigator.credentials.get` через браузер. */
export function bridgeAuthentication(
	options: PublicKeyCredentialRequestOptionsJSON,
): Promise<AuthenticationResponseJSON> {
	return ceremony('get', options, options.rpId) as Promise<AuthenticationResponseJSON>;
}

/** `navigator.credentials.create` через браузер. */
export function bridgeRegistration(
	options: PublicKeyCredentialCreationOptionsJSON,
): Promise<RegistrationResponseJSON> {
	return ceremony('create', options, options.rp.id) as Promise<RegistrationResponseJSON>;
}
