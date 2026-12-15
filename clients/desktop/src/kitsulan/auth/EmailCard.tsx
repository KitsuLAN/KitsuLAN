// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {AccountSecurityCard} from '@app/features/user/components/modals/tabs/account_security_tab/AccountSecurityCard';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {useEffect, useMemo, useState} from 'react';
import {hasEmail, mailText as t} from './Email';
import styles from './Email.module.css';

type Status = {linked: boolean; recovery: boolean; checkIp: boolean};

export function EmailCard({mfa}: {mfa: boolean}) {
	const base = RuntimeConfig.apiEndpoint;
	const api = useMemo(() => createKitsulanApi(base, () => SessionManager.token).identity, [base]);
	const [status, setStatus] = useState<Status>();
	const [mode, setMode] = useState<'idle' | 'address' | 'verify' | 'settings' | 'remove'>('idle');
	const [address, setAddress] = useState('');
	const [password, setPassword] = useState('');
	const [totp, setTotp] = useState('');
	const [code, setCode] = useState('');
	const [recovery, setRecovery] = useState(false);
	const [checkIp, setCheckIp] = useState(false);
	const [error, setError] = useState(false);
	const [busy, setBusy] = useState(false);
	const available = hasEmail(base);
	useEffect(() => {
		const controller = new AbortController();
		void api
			.getEmailStatus({}, {signal: controller.signal})
			.then(setStatus)
			.catch(() => {
				if (!controller.signal.aborted) setError(true);
			});
		return () => controller.abort();
	}, [api]);
	if (!available && !status?.linked) return null;
	const reset = () => {
		setPassword('');
		setTotp('');
		setAddress('');
		setCode('');
		setError(false);
		setRecovery(false);
		setCheckIp(false);
		setMode('idle');
	};
	const submit = async () => {
		if (busy) return;
		setBusy(true);
		setError(false);
		try {
			if (mode === 'address') {
				await api.beginEmailChange({address: address.trim(), password});
				setMode('verify');
			} else {
				setStatus(
					await api.updateEmail({
						password,
						totp,
						code: code.trim(),
						address: address.trim(),
						recovery,
						checkIp,
						remove: mode === 'remove',
					}),
				);
				reset();
			}
		} catch {
			setError(true);
		} finally {
			setBusy(false);
		}
	};
	return (
		<AccountSecurityCard
			title={status?.linked ? t('Почта подтверждена', 'Email verified') : t('Электронная почта', 'Email')}
			description={t(
				'Необязательно. Адрес зашифрован в базе. Работающий сервер и почтовая служба могут его прочитать. Для приватности используйте отдельный адрес.',
				'Optional. Your address is encrypted in storage. The running server and mail service can read it. Use a separate alias for privacy.',
			)}
		>
			<form
				className={styles.form}
				onSubmit={(event) => {
					event.preventDefault();
					void submit();
				}}
			>
				{mode === 'idle' && status && (
					<>
						{status.linked && (
							<div>
								{status.recovery
									? t('Восстановление включено', 'Recovery enabled')
									: t('Восстановление выключено', 'Recovery off')}
								{' · '}
								{status.checkIp
									? t('Проверка IP включена', 'IP checks enabled')
									: t('Проверка IP выключена', 'IP checks off')}
							</div>
						)}
						<div className={styles.actions}>
							{available && (
								<Button type="button" small onClick={() => setMode('address')}>
									{status.linked ? t('Сменить адрес', 'Change address') : t('Добавить адрес', 'Add address')}
								</Button>
							)}
							{available && status.linked && (
								<Button
									type="button"
									small
									variant="secondary"
									onClick={() => {
										setRecovery(status.recovery);
										setCheckIp(status.checkIp);
										setMode('settings');
									}}
								>
									{t('Настроить', 'Settings')}
								</Button>
							)}
							{status.linked && (
								<Button type="button" small variant="secondary" onClick={() => setMode('remove')}>
									{t('Отвязать', 'Unlink')}
								</Button>
							)}
						</div>
					</>
				)}
				{mode !== 'idle' && (
					<>
						{mode === 'address' && (
							<Input
								label={t('Новый адрес для входа', 'New sign-in email')}
								type="email"
								autoComplete="off"
								required
								value={address}
								onChange={(e) => setAddress(e.target.value)}
							/>
						)}
						{mode === 'verify' && (
							<Input
								label={t('Код из письма на новый адрес (10 минут)', 'Code sent to the new address (10 minutes)')}
								autoComplete="one-time-code"
								required
								value={code}
								onChange={(e) => setCode(e.target.value)}
							/>
						)}
						{mode === 'remove' && (
							<p>
								{t(
									'Вход по почте, восстановление и проверка IP будут отключены.',
									'Email sign-in, email recovery and IP checks will be disabled.',
								)}
							</p>
						)}
						{(mode === 'settings' || mode === 'verify') && (
							<>
								<label className={styles.option}>
									<input type="checkbox" checked={recovery} onChange={(e) => setRecovery(e.target.checked)} />
									{t('Разрешить сброс пароля по почте', 'Allow password reset by email')}
								</label>
								<label className={styles.option}>
									<input type="checkbox" checked={checkIp} onChange={(e) => setCheckIp(e.target.checked)} />
									{t(
										'Подтверждать новый IP при входе по паролю или через SSO. Последний IP запоминается по HMAC на 7 дней.',
										'Verify new IPs for password or SSO sign-ins. Keep a keyed hash of the last IP for 7 days.',
									)}
								</label>
							</>
						)}
						<Input
							label={t('Текущий пароль', 'Current password')}
							type="password"
							autoComplete="current-password"
							required
							value={password}
							onChange={(e) => setPassword(e.target.value)}
						/>
						{mfa && mode !== 'address' && (
							<Input
								label={t('Код из приложения', 'Authenticator code')}
								required
								autoComplete="off"
								value={totp}
								onChange={(e) => setTotp(e.target.value)}
							/>
						)}
						<div className={styles.actions}>
							<Button small type="submit" submitting={busy}>
								{mode === 'address'
									? t('Получить код', 'Send code')
									: mode === 'remove'
										? t('Подтвердить отвязку', 'Confirm unlink')
										: t('Сохранить', 'Save')}
							</Button>
							<Button small type="button" disabled={busy} variant="secondary" onClick={reset}>
								{t('Отмена', 'Cancel')}
							</Button>
						</div>
					</>
				)}
				{error && (
					<div role="alert" className={styles.error}>
						{t(
							'Не удалось выполнить запрос. Проверьте данные или повторите позже.',
							'Request failed. Check your details or try later.',
						)}
					</div>
				)}
			</form>
		</AccountSecurityCard>
	);
}
