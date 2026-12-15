// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import * as AuthenticationCommands from '@app/features/auth/commands/AuthenticationCommands';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import Users from '@app/features/user/state/Users';
import {createKitsulanApi, kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {UserAuthenticatorTypes} from '@fluxer/constants/src/UserConstants';
import {ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {observer} from 'mobx-react-lite';
import {useEffect, useRef, useState} from 'react';
import {exportFile} from './ExportFile';
import {mailText as t} from './Email';
import styles from './Email.module.css';

export const SelfService = observer(({disable = false, onDone}: {disable?: boolean; onDone?: () => void}) => {
	const [editing, setEditing] = useState(disable);
	const [password, setPassword] = useState('');
	const [totp, setTotp] = useState('');
	const [error, setError] = useState('');
	const [busy, setBusy] = useState(false);
	const [pages, setPages] = useState(0);
	const [done, setDone] = useState(false);
	const request = useRef<AbortController | null>(null);
	useEffect(() => () => request.current?.abort(), []);
	const mfa = Users.getCurrentUser()?.authenticatorTypes?.includes(UserAuthenticatorTypes.TOTP);
	const cancel = () => {
		request.current?.abort();
		setEditing(false);
		setPassword('');
		setTotp('');
		setError('');
		onDone?.();
	};
	const submit = async () => {
		if (busy) return;
		const token = SessionManager.token;
		const base = RuntimeConfig.apiEndpoint;
		const api = createKitsulanApi(
			base,
			() => token,
			(url, opts) => fetch(url, {...opts, redirect: 'error', credentials: 'omit', referrerPolicy: 'no-referrer'}),
		).identity;
		const controller = (request.current = new AbortController());
		const signal = controller.signal;
		setBusy(true);
		setError('');
		setPages(0);
		setPassword('');
		setTotp('');
		try {
			if (disable) {
				await api.disableAccount({password, totp}, {signal});
				if (!signal.aborted && token === SessionManager.token) {
					onDone?.();
					await AuthenticationCommands.logout({notifyServer: false});
				}
				return;
			}
			const file = await exportFile(
				async (cursor) => {
					const page = await api.exportAccount(cursor ? {cursor} : {password, totp}, {signal});
					if (token !== SessionManager.token || base !== RuntimeConfig.apiEndpoint) controller.abort();
					return page;
				},
				setPages,
				signal,
			);
			const url = URL.createObjectURL(file);
			const a = document.createElement('a');
			a.href = url;
			a.download = 'kitsulan-' + new Date().toISOString().slice(0, 10) + '.json';
			a.click();
			window.setTimeout(() => URL.revokeObjectURL(url), 60000);
			setDone(true);
			setEditing(false);
		} catch (e) {
			if (signal.aborted) return;
			const reason = kitsulanError(e)?.reason;
			setError(
				reason === ErrorReason.OWNS_GUILDS
					? t('Сначала передайте владение всеми сообществами.', 'Transfer ownership of all your communities first.')
					: reason === ErrorReason.LAST_ADMIN
						? t('Сначала назначьте другого администратора инстанса.', 'Appoint another instance administrator first.')
						: t(
								'Проверьте пароль и второй фактор и повторите попытку.',
								'Check your password and second factor and try again.',
							),
			);
		} finally {
			setBusy(false);
		}
	};
	const action = disable ? t('Отключить аккаунт', 'Disable account') : t('Скачать JSON', 'Download JSON');
	return (
		<form
			className={styles.form}
			onSubmit={(e) => {
				e.preventDefault();
				void submit();
			}}
		>
			<p>
				{disable
					? t(
							'Все сеансы и голосовые подключения завершатся. Данные сохранятся. Для возврата войдите и подтвердите включение аккаунта. Сначала передайте все сообщества другому владельцу.',
							'All sessions and voice connections will close. Your data will be kept. Sign in and confirm to reactivate. Transfer ownership of all communities first.',
						)
					: t(
							'Профиль, настройки, связи, сообщества и ваши сообщения с описанием вложений. Файлы не включены. В JSON могут быть личные сообщения и заметки. Храните его в безопасном месте.',
							'Your profile, settings, connections, communities and messages with attachment details. Files are excluded. The JSON may contain private messages and notes. Store it securely.',
						)}
			</p>
			{editing ? (
				<>
					<Input
						required
						type="password"
						autoComplete="current-password"
						disabled={busy}
						label={t('Текущий пароль', 'Current password')}
						value={password}
						onChange={(e) => setPassword(e.target.value)}
					/>
					{mfa && (
						<Input
							required
							autoComplete="one-time-code"
							disabled={busy}
							label={t('Код приложения или восстановления', 'Authenticator or recovery code')}
							value={totp}
							onChange={(e) => setTotp(e.target.value)}
						/>
					)}
					{busy && pages > 0 && (
						<p role="status">
							{t('Получено страниц', 'Pages received')} {pages}
						</p>
					)}
					{error && (
						<p role="alert" className={styles.error}>
							{error}
						</p>
					)}
					<div className={styles.actions}>
						<Button type="submit" variant={disable ? 'danger' : 'primary'} submitting={busy}>
							{action}
						</Button>
						<Button type="button" variant="secondary" disabled={disable && busy} onClick={cancel}>
							{t('Отмена', 'Cancel')}
						</Button>
					</div>
				</>
			) : (
				<>
					{done && <p role="status">{t('Файл подготовлен для скачивания.', 'File prepared for download.')}</p>}
					<div className={styles.actions}>
						<Button
							type="button"
							onClick={() => {
								setEditing(true);
								setDone(false);
							}}
						>
							{t('Выгрузить мои данные', 'Export my data')}
						</Button>
					</div>
				</>
			)}
		</form>
	);
});
