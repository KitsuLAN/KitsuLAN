// SPDX-License-Identifier: AGPL-3.0-or-later
import AccountStorage from '@app/features/auth/state/AccountStorage';
import type {StoredAccount} from '@app/features/auth/state/AccountStorageContract';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {PreviewOauthConsentResponse} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {useEffect, useState} from 'react';
import {createRoot} from 'react-dom/client';
import styles from './ConsentPage.module.css';

const query = location.search.slice(1);
const t = (ru: string, en: string) => (navigator.language.startsWith('ru') ? ru : en);
const title = t('Доступ к аккаунту', 'Account access');
document.title = title + ' · KitsuLAN';

function ConsentPage() {
	const [accounts, setAccounts] = useState<StoredAccount[]>([]);
	const [account, setAccount] = useState<StoredAccount>();
	const [preview, setPreview] = useState<PreviewOauthConsentResponse>();
	const [guilds, setGuilds] = useState(false);
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState('');
	async function load() {
		setError('');
		setBusy(true);
		try {
			await AccountStorage.init();
			const {records} = await AccountStorage.getAllAccounts();
			setAccounts(
				records.filter(
					(a) => a.isValid !== false && a.token && a.instance?.apiEndpoint.replace(/\/+$/, '') === location.origin,
				),
			);
		} catch {
			setError(t('Не удалось прочитать список аккаунтов.', 'Could not load accounts.'));
		} finally {
			setBusy(false);
		}
	}
	useEffect(() => {
		void load();
	}, []);
	async function choose(a: StoredAccount) {
		setError('');
		setBusy(true);
		try {
			const info = await createKitsulanApi(location.origin, () => a.token).identity.previewOauthConsent({query});
			setAccount(a);
			setPreview(info);
			setGuilds(info.scope.split(' ').includes('guilds'));
		} catch {
			setError(t('Запрос недействителен или сеанс завершён.', 'Invalid request or expired session.'));
		} finally {
			setBusy(false);
		}
	}
	async function decide(approve: boolean) {
		if (!account || !preview || busy) return;
		setBusy(true);
		setError('');
		try {
			const result = await createKitsulanApi(location.origin, () => account.token).identity.decideOauthConsent({
				query,
				revision: preview.revision,
				approve,
				guilds,
			});
			if (!result.location.startsWith(preview.redirectUri + '?')) throw new Error();
			location.replace(result.location);
		} catch {
			setError(
				t(
					'Запрос изменился или устарел. Выберите аккаунт заново.',
					'Request changed or expired. Choose an account again.',
				),
			);
			setPreview(undefined);
			setBusy(false);
		}
	}
	const scopes = preview?.scope.split(' ') ?? [];
	return (
		<main className={styles.page}>
			<section>
				<small>KitsuLAN · {location.host}</small>
				<h1>{title}</h1>
				{preview ? (
					<>
						<p>
							<strong dir="auto">{preview.name}</strong> · ID {preview.applicationId.toString()}
						</p>
						<p>
							{t('Аккаунт', 'Account')} <bdi>@{preview.username}</bdi>
						</p>
						<p>
							{t('После ответа вы перейдёте по адресу', 'After your decision you will go to')}{' '}
							<code>{preview.redirectUri}</code>
						</p>
						{scopes.includes('identify') && (
							<p>
								{t(
									'Приложение получит ID, имя пользователя и отображаемое имя.',
									'The app will receive your ID, username and display name.',
								)}
							</p>
						)}
						{scopes.includes('guilds') && (
							<label>
								<input
									type="checkbox"
									checked={guilds}
									disabled={busy || scopes.length === 1}
									onChange={(e) => setGuilds(e.target.checked)}
								/>{' '}
								{t('Передать названия и ID моих сообществ', 'Share my community names and IDs')}
							</label>
						)}
						<p>
							{t(
								'Доступ на срок до 30 дней. Его можно отозвать в настройках авторизованных приложений.',
								'Access lasts up to 30 days. Revoke it under Authorized applications.',
							)}
						</p>
						<button disabled={busy} onClick={() => decide(true)}>
							{t('Разрешить', 'Authorize')}
						</button>
						<button disabled={busy} onClick={() => decide(false)}>
							{t('Отказать', 'Deny')}
						</button>
						<button disabled={busy} onClick={() => setPreview(undefined)}>
							{t('Сменить аккаунт', 'Switch account')}
						</button>
					</>
				) : (
					<>
						<p>{t('Выберите аккаунт для просмотра запроса.', 'Choose an account to review the request.')}</p>
						{accounts.map((a) => (
							<button key={a.userId} disabled={busy} onClick={() => choose(a)}>
								{a.userData?.username ?? a.userId}
							</button>
						))}
						<a href="/" target="_blank" rel="noopener noreferrer">
							{t('Войти в новой вкладке', 'Sign in in a new tab')}
						</a>
						<button disabled={busy} onClick={load}>
							{t('Обновить список', 'Refresh accounts')}
						</button>
					</>
				)}
				{error && <p role="alert">{error}</p>}
			</section>
		</main>
	);
}
const root = document.getElementById('root');
if (root && window.top === window.self) createRoot(root).render(<ConsentPage />);
