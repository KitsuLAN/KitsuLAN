// SPDX-License-Identifier: AGPL-3.0-or-later
import type {StoredAccount} from '@app/features/auth/state/AccountStorageContract';
import Logo from '@app/media/images/kitsulan-logo-color.svg?react';
import type {ReactNode} from 'react';
import styles from './ServicePage.module.css';

export const text = (ru: string, en: string) => (navigator.language.startsWith('ru') ? ru : en);

export function ServicePage({children}: {children: ReactNode}) {
	return (
		<main className={styles.page} lang={text('ru', 'en')}>
			<section>
				<header>
					<Logo width={36} height={36} aria-hidden="true" />
					<div>
						<strong>KitsuLAN</strong>
						<small dir="ltr">{location.host}</small>
					</div>
				</header>
				{children}
			</section>
		</main>
	);
}

interface PickerProps {
	accounts: StoredAccount[];
	busy: boolean;
	choose: (account: StoredAccount) => void;
	load: () => void;
	prompt: string;
}

export function AccountPicker({accounts, busy, choose, load, prompt}: PickerProps) {
	return (
		<>
			<p>{prompt}</p>
			{accounts.map((a) => (
				<button key={a.userId} disabled={busy} onClick={() => choose(a)} data-action="account">
					<bdi>{a.userData?.username ?? a.userId}</bdi>
					<span aria-hidden="true">→</span>
				</button>
			))}
			<a href="/" target="_blank" rel="noopener noreferrer">
				{text('Войти в новой вкладке', 'Sign in in a new tab')}
			</a>
			<button disabled={busy} onClick={load}>
				{text('Обновить список', 'Refresh accounts')}
			</button>
		</>
	);
}
