// SPDX-License-Identifier: AGPL-3.0-or-later
import {deriveAccountStorageKey} from '@app/features/auth/state/AccountStorageKey';
import {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import {categories} from './DirectoryCategories';
import AccountStorage from '@app/features/auth/state/AccountStorage';
import type {StoredAccount} from '@app/features/auth/state/AccountStorageContract';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {type DirectoryCard, DirectoryView} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {useEffect, useState} from 'react';
import {createRoot} from 'react-dom/client';
import styles from '@app/kitsulan/applications/ConsentPage.module.css';

const t = (ru: string, en: string) => (navigator.language.startsWith('ru') ? ru : en);
const title = t('Сообщество', 'Community');
document.title = title + ' · KitsuLAN';
const rawId = location.hash.slice(1);
const id = /^[1-9][0-9]{0,18}$/.test(rawId) ? BigInt(rawId) : 0n;

// Перед переходом в лобби выбираем именно тот аккаунт, которым вступили.
// В адресе нет данных аккаунта, а в колонку попадает только ключ хранилища.
function selectLocalAccount(account: StoredAccount) {
	const key = deriveAccountStorageKey(account);
	if (!key) return;
	const slots = new ShellSlots();
	const selected = slots.snapshot().slots.find((s) => s.accountKey === key);
	if (selected) slots.activate(selected.id);
	else slots.add(location.origin, key);
}

function PartnerPage() {
	const [accounts, setAccounts] = useState<StoredAccount[]>([]);
	const [account, setAccount] = useState<StoredAccount>();
	const [card, setCard] = useState<DirectoryCard>();
	const [confirm, setConfirm] = useState(false);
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
		setBusy(true);
		setError('');
		setConfirm(false);
		try {
			const {cards} = await createKitsulanApi(location.origin, () => a.token).home.listDirectory({
				view: DirectoryView.PUBLIC,
				sharedGuildId: id,
			});
			const current = cards.find((c) => c.guildId === id && c.details?.shareWithPartners);
			if (!current) throw new Error();
			setAccount(a);
			setCard(current);
		} catch {
			setError(t('Карточка недоступна или срок сеанса истёк.', 'Listing unavailable or session expired.'));
		} finally {
			setBusy(false);
		}
	}
	async function join() {
		if (!account || !card || busy) return;
		if ((card.nsfw || card.contentWarning) && !confirm) {
			setConfirm(true);
			return;
		}
		setBusy(true);
		setError('');
		try {
			await createKitsulanApi(location.origin, () => account.token).home.joinDirectory({
				guildId: id,
				version: card.version,
				acceptNsfw: card.nsfw,
				acceptContentWarning: card.contentWarning,
			});
			setCard({...card, member: true});
			setConfirm(false);
		} catch {
			setCard(undefined);
			setError(t('Не удалось вступить. Откройте карточку заново.', 'Could not join. Open the listing again.'));
		} finally {
			setBusy(false);
		}
	}
	return (
		<main className={styles.page}>
			<section>
				<small>KitsuLAN · {location.host}</small>
				{id === 0n || id > 9223372036854775807n ? (
					<p role="alert">{t('Неверная ссылка', 'Invalid link')}</p>
				) : card && account ? (
					<>
						<h1 dir="auto">{card.name}</h1>
						<p>
							{t('Аккаунт', 'Account')} <bdi>{account.userData?.username ?? account.userId}</bdi>
						</p>
						{card.nsfw && <strong>{t('18+ · Только для взрослых', '18+ · Adults only')}</strong>}
						{card.contentWarning && (
							<p>
								{t('Предупреждение о содержимом', 'Content warning')} {card.warningText}
							</p>
						)}
						<p>
							{categories(t).get(card.details?.category ?? '')} · {card.details?.language.toUpperCase()}
						</p>
						<p dir="auto">{card.details?.description}</p>
						<p>{card.details?.tags.map((tag) => '#' + tag).join(' ')}</p>
						{card.member ? (
							<>
								<p>{t('Вы состоите в этом сообществе.', 'You are a member of this community.')}</p>
								<a onClick={() => selectLocalAccount(account)} href={'/channels/' + id.toString() + '/lobby'}>
									{t('Открыть сообщество', 'Open community')}
								</a>
							</>
						) : (
							<>
								{confirm && (
									<p>
										{t(
											'Я ознакомился с предупреждением и подтверждаю, что могу просматривать это содержимое.',
											'I have read the warning and confirm I can view this content.',
										)}
									</p>
								)}
								<button disabled={busy || !card.joinable} onClick={join}>
									{!card.joinable
										? t('Вход недоступен', 'Unavailable')
										: confirm
											? t('Подтвердить и вступить', 'Confirm and join')
											: t('Вступить', 'Join')}
								</button>
							</>
						)}
						<button disabled={busy} onClick={() => setCard(undefined)}>
							{t('К выбору аккаунта', 'Back to accounts')}
						</button>
					</>
				) : (
					<>
						<h1>{title}</h1>
						<p>
							{t(
								'Выберите аккаунт этого инстанса для просмотра карточки.',
								'Choose an account on this instance to view the listing.',
							)}
						</p>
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
if (root && window.top === window.self) createRoot(root).render(<PartnerPage />);
