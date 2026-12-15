// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {AccountSecurityCard} from '@app/features/user/components/modals/tabs/account_security_tab/AccountSecurityCard';
import {ssoProviders} from '@app/kitsulan/instance/InstanceSso';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {SsoConnection} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {useEffect, useMemo, useState} from 'react';
import {mailText as t} from './Email';
import styles from './Email.module.css';

export function SsoCard({mfa}: {mfa: boolean}) {
	const base = RuntimeConfig.apiEndpoint;
	const api = useMemo(() => createKitsulanApi(base, () => SessionManager.token).identity, [base]);
	const [rows, setRows] = useState<SsoConnection[]>([]);
	const [editing, setEditing] = useState<bigint>();
	const [password, setPassword] = useState('');
	const [totp, setTotp] = useState('');
	const [error, setError] = useState(false);
	const [busy, setBusy] = useState(false);
	useEffect(() => {
		const controller = new AbortController();
		void api
			.listSsoConnections({}, {signal: controller.signal})
			.then((r) => setRows(r.connections))
			.catch(() => {
				if (!controller.signal.aborted) setError(true);
			});
		return () => controller.abort();
	}, [api]);
	const providers = ssoProviders(base);
	if (!providers.length && !rows.length) return null;
	const edit = (id?: bigint) => {
		setEditing(id);
		setPassword('');
		setTotp('');
		setError(false);
	};
	const save = async (row: SsoConnection) => {
		if (busy) return;
		setBusy(true);
		try {
			await api.setSsoLogin({id: row.id, enabled: !row.enabled, password, totp});
			edit();
			setRows((await api.listSsoConnections({})).connections);
		} catch {
			setError(true);
		} finally {
			setBusy(false);
		}
	};
	return (
		<AccountSecurityCard
			title={t('Вход через внешние сервисы', 'External sign-in')}
			description={t(
				'Привяжите аккаунт в «Подключениях» и разрешите вход отдельно. Сервис будет знать о входе. Видимость профиля и восстановление не изменятся.',
				'Link an account in Connections, then allow sign-in here. The provider will know when you sign in. Profile visibility and recovery stay unchanged.',
			)}
		>
			{rows.map((row) => (
				<form
					key={String(row.id)}
					className={styles.form}
					onSubmit={(e) => {
						e.preventDefault();
						void save(row);
					}}
				>
					<strong>
						{providers.find((p) => p.id === row.providerId)?.name ?? row.providerId} · {row.name}
					</strong>
					{!row.available && (
						<p>
							{t(
								'Сервис отключён или привязка требует повторного подтверждения в «Подключениях».',
								'The provider is unavailable or you need to unlink and reconnect this account in Connections.',
							)}
						</p>
					)}
					{editing === row.id ? (
						<>
							<Input
								required
								value={password}
								type="password"
								autoComplete="current-password"
								label={t('Текущий пароль', 'Current password')}
								onChange={(e) => setPassword(e.target.value)}
							/>
							{mfa && (
								<Input
									required
									label={t('Код из приложения', 'Authenticator code')}
									value={totp}
									autoComplete="one-time-code"
									onChange={(e) => setTotp(e.target.value)}
								/>
							)}
							<div className={styles.actions}>
								<Button type="submit" submitting={busy} small>
									{t('Подтвердить', 'Confirm')}
								</Button>
								<Button type="button" small disabled={busy} variant="secondary" onClick={() => edit()}>
									{t('Отмена', 'Cancel')}
								</Button>
							</div>
						</>
					) : (
						(row.available || row.enabled) && (
							<div className={styles.actions}>
								<Button type="button" small disabled={busy} variant="secondary" onClick={() => edit(row.id)}>
									{row.enabled ? t('Запретить вход', 'Disable sign-in') : t('Разрешить вход', 'Allow sign-in')}
								</Button>
							</div>
						)
					)}
				</form>
			))}
			{error && (
				<p role="alert" className={styles.form}>
					{t('Проверьте данные и повторите попытку.', 'Check your details and try again.')}
				</p>
			)}
		</AccountSecurityCard>
	);
}
