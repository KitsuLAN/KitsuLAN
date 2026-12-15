// SPDX-License-Identifier: AGPL-3.0-or-later
import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import type {Session} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {mailText as t} from './Email';
import styles from './Email.module.css';

function confirmReturn(signal?: AbortSignal): Promise<boolean> {
	return new Promise((resolve) => {
		const dialog = document.createElement('dialog');
		dialog.className = styles.dialog;
		const form = document.createElement('form');
		form.method = 'dialog';
		form.className = styles.form;
		const title = document.createElement('strong');
		title.textContent = t('Включить аккаунт?', 'Reactivate your account?');
		dialog.setAttribute('aria-label', title.textContent);
		const note = document.createElement('p');
		note.textContent = t(
			'Вы временно отключили аккаунт. Подтвердите возвращение в течение пяти минут. При отмене аккаунт останется отключённым.',
			'You temporarily disabled this account. Confirm within five minutes to sign in. Cancel to leave it disabled.',
		);
		const actions = document.createElement('div');
		actions.className = styles.actions;
		const cancel = document.createElement('button');
		cancel.type = 'button';
		cancel.textContent = t('Отмена', 'Cancel');
		const close = () => dialog.close();
		cancel.onclick = close;
		const ok = document.createElement('button');
		ok.type = 'submit';
		ok.value = 'yes';
		ok.textContent = t('Включить и войти', 'Reactivate and sign in');
		actions.append(cancel, ok);
		form.append(title, note, actions);
		dialog.append(form);
		dialog.onclose = () => {
			signal?.removeEventListener('abort', close);
			dialog.remove();
			resolve(dialog.returnValue === 'yes' && !signal?.aborted);
		};
		document.body.append(dialog);
		dialog.showModal();
		cancel.focus();
		signal?.addEventListener('abort', close, {once: true});
		if (signal?.aborted) close();
	});
}

export async function loginToken(
	api: KitsulanApi['identity'],
	session?: Session,
	signal?: AbortSignal,
): Promise<string> {
	if (session?.reactivationTicket) {
		if (!(await confirmReturn(signal))) {
			throw new ConnectError(t('Аккаунт остался отключённым.', 'Your account remains disabled.'), Code.Canceled);
		}
		session = (await api.reactivateAccount({ticket: session.reactivationTicket}, {signal})).session;
	}
	if (!session?.token) throw new ConnectError('Missing session', Code.Unauthenticated);
	return session.token;
}
