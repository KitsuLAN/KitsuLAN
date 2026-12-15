// SPDX-License-Identifier: AGPL-3.0-or-later
import {i18n} from '@lingui/core';
import styles from './Email.module.css';

export const mailText = (ru: string, en: string) => (i18n.locale.toLowerCase().startsWith('ru') ? ru : en);
const enabled = new Set<string>();
export function rememberEmail(base: string, available: boolean) {
	if (available) enabled.add(base);
	else enabled.delete(base);
}
export function hasEmail(base?: string) {
	return !!base && enabled.has(base.replace(/\/+$/, ''));
}

// Отдельный диалог не передаёт код через REST Fluxer и его журнал.
export function askEmailCode(signal?: AbortSignal): Promise<string> {
	return new Promise((resolve) => {
		const dialog = document.createElement('dialog');
		dialog.className = styles.dialog;
		const form = document.createElement('form');
		form.className = styles.form;
		form.method = 'dialog';
		const title = document.createElement('strong');
		title.textContent = mailText('Вход с нового IP', 'Sign-in from a new IP');
		dialog.setAttribute('aria-label', title.textContent);
		const label = document.createElement('label');
		label.textContent = mailText(
			'Введите код из письма. Он действует 10 минут.',
			'Enter the code from your email. It expires in 10 minutes.',
		);
		const input = document.createElement('input');
		input.id = label.htmlFor = 'kitsulan-email-code';
		input.autocomplete = 'one-time-code';
		input.required = true;
		input.maxLength = 10;
		const actions = document.createElement('div');
		actions.className = styles.actions;
		const submit = document.createElement('button');
		submit.type = 'submit';
		submit.value = 'verify';
		submit.textContent = mailText('Подтвердить', 'Verify');
		const cancel = document.createElement('button');
		cancel.type = 'button';
		cancel.textContent = mailText('Отмена', 'Cancel');
		const close = () => dialog.close();
		cancel.onclick = close;
		actions.append(submit, cancel);
		form.append(title, label, input, actions);
		dialog.append(form);
		dialog.onclose = () => {
			signal?.removeEventListener('abort', close);
			dialog.remove();
			resolve(dialog.returnValue === 'verify' ? input.value.trim() : '');
		};
		document.body.append(dialog);
		dialog.showModal();
		input.focus();
		signal?.addEventListener('abort', close, {once: true});
		if (signal?.aborted) close();
	});
}
