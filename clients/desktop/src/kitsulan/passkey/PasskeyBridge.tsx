// SPDX-License-Identifier: AGPL-3.0-or-later
// Мост WebAuthn в окне аккаунта приложения Tauri (Р315, Р331). В окне ключа нет: его спрашивает
// системный браузер на странице сервера `/passkey`, ответ возвращается через оболочку
// (`ShellPasskeys`, команда `passkey_ceremony`). Экранам Fluxer мост отдаёт тот же JSON, что
// `@simplewebauthn/browser`, и те же имена ошибок, — вход, окно подтверждения и свои ключи работают
// без правок. Пока браузер открыт, окно показывает «Продолжите в браузере».

import * as Modal from '@app/features/app/components/dialogs/Modal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import type {
	AuthenticationResponseJSON,
	PublicKeyCredentialCreationOptionsJSON,
	PublicKeyCredentialRequestOptionsJSON,
	RegistrationResponseJSON,
} from '@simplewebauthn/browser';

const MODAL_KEY = 'kitsulan-passkey-bridge';
const TITLE = msg`Finish in your browser`;
const DESCRIPTION = msg`KitsuLAN opened the passkey page of your server in the browser. Use your passkey there, and the app will continue on its own.`;
const OPEN_AGAIN = msg`Open again`;
const CANCEL = msg`Cancel`;

interface WaitingModalProps {
	readonly onReopen: () => void;
	readonly onCancel: () => void;
}

function WaitingModal({onReopen, onCancel}: WaitingModalProps) {
	const {i18n} = useLingui();
	const cancel = () => {
		ModalCommands.popWithKey(MODAL_KEY);
		onCancel();
	};
	return (
		<Modal.Root size="small" centered onClose={cancel}>
			<Modal.Header title={i18n._(TITLE)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={cancel}>
					{i18n._(CANCEL)}
				</Button>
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

let sequence = 0;

function ceremony(kind: 'get' | 'create', options: unknown, rpId: string | undefined): Promise<unknown> {
	const page = pageUrl(rpId);
	if (page === null) return Promise.reject(named('NotSupportedError', 'passkey bridge: no instance'));
	const id = `${Date.now().toString(36)}-${++sequence}`;
	return new Promise((resolve, reject) => {
		const stop = onShellMessage((message) => {
			if (message.type !== 'passkey-result' || message.id !== id) return;
			stop();
			ModalCommands.popWithKey(MODAL_KEY);
			const response = message.response;
			if (message.error !== null) reject(bridgeError(message.error));
			else if (typeof response === 'object' && response !== null && 'response' in response) resolve(response);
			else reject(bridgeError('bad_answer'));
		});
		ModalCommands.popWithKey(MODAL_KEY);
		ModalCommands.pushWithKey(
			modal(() => (
				<WaitingModal
					onReopen={() => postToShell({type: 'passkey-reopen', id})}
					onCancel={() => postToShell({type: 'passkey-cancel', id})}
				/>
			)),
			MODAL_KEY,
		);
		postToShell({type: 'passkey', id, page, kind, options});
	});
}

/** `navigator.credentials.get` через системный браузер. */
export function bridgeAuthentication(
	options: PublicKeyCredentialRequestOptionsJSON,
): Promise<AuthenticationResponseJSON> {
	return ceremony('get', options, options.rpId) as Promise<AuthenticationResponseJSON>;
}

/** `navigator.credentials.create` через системный браузер. */
export function bridgeRegistration(
	options: PublicKeyCredentialCreationOptionsJSON,
): Promise<RegistrationResponseJSON> {
	return ceremony('create', options, options.rp.id) as Promise<RegistrationResponseJSON>;
}
