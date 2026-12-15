// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {OauthGrant} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {useEffect, useState} from 'react';
import styles from './ApplicationsTab.module.css';

function api() {
	return createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token).identity;
}
const failed = () => t('Не удалось выполнить запрос. Попробуйте снова.', 'Request failed. Please try again.');

export function OAuthControls({id}: {id: bigint}) {
	const [open, setOpen] = useState(false);
	const [registered, setRegistered] = useState(false);
	const [redirectUri, setUri] = useState('');
	const [confidential, setPrivate] = useState(false);
	const [secret, setSecret] = useState('');
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState('');
	async function toggle() {
		setSecret('');
		setError('');
		if (open) {
			setOpen(false);
			return;
		}
		setBusy(true);
		try {
			const data = await api().listOauthApplications({});
			const client = data.clients.find((x) => x.applicationId === id);
			setRegistered(!!client);
			setUri(client?.redirectUri ?? '');
			setPrivate(!!client?.confidential);
			setOpen(true);
		} catch {
			setError(failed());
		} finally {
			setBusy(false);
		}
	}
	async function save(disable: boolean) {
		if (
			registered &&
			!window.confirm(
				t(
					'Все коды и разрешения приложения будут отозваны. Продолжить?',
					'All codes and grants for this app will be revoked. Continue?',
				),
			)
		)
			return;
		setBusy(true);
		setError('');
		setSecret('');
		try {
			const result = await api().configureOauthClient({
				client: {applicationId: id, redirectUri: redirectUri.trim(), confidential},
				disable,
			});
			setRegistered(!disable);
			setSecret(result.clientSecret);
			setUri(disable ? '' : redirectUri.trim());
			if (disable) setPrivate(false);
		} catch {
			setError(t('Проверьте адрес возврата и повторите попытку.', 'Check the redirect URI and try again.'));
		} finally {
			setBusy(false);
		}
	}
	return (
		<div className={styles.group}>
			<div className={styles.actions}>
				<Button small variant="secondary" disabled={busy} onClick={toggle}>
					{open ? t('Закрыть OAuth2', 'Close OAuth2') : 'OAuth2'}
				</Button>
			</div>
			{open && (
				<>
					<p>
						{t(
							'HTTPS без параметров и фрагмента. HTTP доступен для localhost и петлевых адресов.',
							'HTTPS without query or fragment. HTTP is available for localhost and loopback addresses.',
						)}
					</p>
					<Input
						label="Redirect URI"
						value={redirectUri}
						disabled={busy}
						placeholder="https://example.com/callback"
						onChange={(e) => setUri(e.target.value)}
					/>
					<label>
						<input
							type="checkbox"
							style={{appearance: 'auto'}}
							checked={confidential}
							disabled={busy}
							onChange={(e) => setPrivate(e.target.checked)}
						/>{' '}
						{t('Серверное приложение с секретом', 'Server application with a secret')}
					</label>
					<p>
						{t(
							'PKCE S256 обязателен. Сохранение заменяет настройки и перевыпускает секрет серверного приложения.',
							'PKCE S256 is required. Saving replaces the configuration and rotates the server client secret.',
						)}
					</p>
					<div className={styles.actions}>
						<Button small disabled={busy || !redirectUri.trim()} onClick={() => save(false)}>
							{registered ? t('Заменить настройки', 'Replace configuration') : t('Включить OAuth2', 'Enable OAuth2')}
						</Button>
						{registered && (
							<Button small variant="secondary" disabled={busy} onClick={() => save(true)}>
								{t('Отключить OAuth2', 'Disable OAuth2')}
							</Button>
						)}
					</div>
					{secret && (
						<>
							<strong>
								{t(
									'Сохраните секрет сейчас. После закрытия он исчезнет.',
									'Save this secret now. It disappears when you close this panel.',
								)}
							</strong>
							<code>{secret}</code>
						</>
					)}
				</>
			)}
			{error && <p role="alert">{error}</p>}
		</div>
	);
}

export function AuthorizedApplicationsTab() {
	const [items, setItems] = useState<OauthGrant[]>([]);
	const applications = new Map<bigint, {name: string; grants: OauthGrant[]}>();
	for (const grant of items) {
		const app = applications.get(grant.applicationId);
		if (app) app.grants.push(grant);
		else applications.set(grant.applicationId, {name: grant.name, grants: [grant]});
	}
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState('');
	async function load(id?: bigint) {
		setBusy(true);
		setError('');
		try {
			if (id) await api().revokeOauthGrant({applicationId: id});
			setItems((await api().listOauthApplications({})).grants);
		} catch {
			setError(failed());
		} finally {
			setBusy(false);
		}
	}
	useEffect(() => {
		void load();
	}, []);
	return (
		<section className={styles.panel}>
			<h2>{t('Авторизованные приложения', 'Authorized applications')}</h2>
			<p>
				{t(
					'Отзыв отключает все разрешения приложения для вашего аккаунта. Установленные боты продолжат работать.',
					'Revoking removes all grants for this app on your account. Installed bots will keep working.',
				)}
			</p>
			{error && <p role="alert">{error}</p>}
			{!busy && !error && !items.length && (
				<p>{t('Доступ не выдан ни одному приложению.', 'No applications have access.')}</p>
			)}
			{Array.from(applications, ([id, app]) => (
				<article key={id.toString()} className={styles.card}>
					<strong dir="auto">{app.name}</strong>
					<code>ID {id.toString()}</code>
					{app.grants.map((g) => (
						<div key={g.scope}>
							<p>
								{g.scope
									.split(' ')
									.map((s) =>
										s === 'identify'
											? t('Публичный профиль', 'Public profile')
											: t('Список сообществ', 'Community list'),
									)
									.join(' · ')}
							</p>
							<p>
								{t('До ', 'Until ')}
								{new Date(Number(g.expiresAt) * 1000).toLocaleString()}
							</p>
						</div>
					))}
					<div className={styles.actions}>
						<Button small disabled={busy} onClick={() => load(id)}>
							{t('Отозвать доступ', 'Revoke access')}
						</Button>
					</div>
				</article>
			))}
			<div className={styles.actions}>
				<Button small variant="secondary" disabled={busy} onClick={() => load()}>
					{t('Обновить', 'Refresh')}
				</Button>
			</div>
		</section>
	);
}
