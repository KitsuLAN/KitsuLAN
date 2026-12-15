// SPDX-License-Identifier: AGPL-3.0-or-later
import {Button} from '@app/features/ui/button/Button';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {homeApi} from '@app/kitsulan/home/HomeStore';
import type {DirectoryPeer, ListDirectoryPeersResponse} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {useEffect, useState} from 'react';
import styles from './Directory.module.css';

export function DirectoryPeers() {
	const [data, setData] = useState<ListDirectoryPeersResponse>();
	const [keys, setKeys] = useState<Record<string, string>>({});
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState('');
	const [confirm, setConfirm] = useState('');
	async function load(peer?: DirectoryPeer) {
		setBusy(true);
		setError('');
		setConfirm('');
		try {
			if (peer) {
				await homeApi().home.setDirectoryPeer({
					origin: peer.origin,
					version: peer.version,
					publicKey: peer.publicKey ? '' : keys[peer.origin]?.trim(),
				});
				setKeys({});
				setData(undefined);
			}
			setData(await homeApi().home.listDirectoryPeers({}));
		} catch {
			setError(
				t(
					'Проверьте ключ, права администратора и настройки второго фактора. Затем обновите список.',
					'Check the key, admin permissions and second factor settings. Then refresh the list.',
				),
			);
		} finally {
			setBusy(false);
		}
	}
	useEffect(() => {
		void load();
	}, []);
	return (
		<div className={styles.form}>
			<h3>{t('Прямые партнёры', 'Direct partners')}</h3>
			<p>
				{t(
					'Оба администратора должны сверить адрес и открытый ключ по независимому каналу. После подтверждения партнёр сможет получать одобренные карточки с разрешением на показ в союзе.',
					'Both administrators must verify addresses and public keys independently. Confirming allows this partner to fetch listings approved for sharing.',
				)}
			</p>
			{error && <p role="alert">{error}</p>}
			{data && (
				<>
					<strong>{t('Наш открытый ключ Ed25519', 'Our Ed25519 public key')}</strong>
					<code className={styles.peerKey}>{data.publicKey}</code>
					{!data.peers.length && (
						<p>
							{t(
								'Хостер пока не указал разрешённые адреса в KITSULAN_DIRECTORY_ORIGINS.',
								'The host has not configured KITSULAN_DIRECTORY_ORIGINS yet.',
							)}
						</p>
					)}
					{data.peers.map((p) => (
						<article key={p.origin} className={styles.card}>
							<strong>{p.origin}</strong>
							{p.publicKey ? (
								<>
									<code className={styles.peerKey}>{p.publicKey}</code>
									<p>
										{!p.allowed
											? t('Хостер отключил адрес', 'Disabled by host')
											: p.syncedAt === 0n
												? t('Ожидаем первый обмен', 'Waiting for first sync')
												: t('Последний успешный обмен ', 'Last successful sync ') +
													new Date(Number(p.syncedAt) * 1000).toLocaleString()}
									</p>
									{confirm === p.origin ? (
										<>
											<p>
												{t(
													'Отключить обмен и удалить все полученные карточки?',
													'Disconnect and delete all imported listings?',
												)}
											</p>
											<div className={styles.actions}>
												<Button small disabled={busy} onClick={() => load(p)}>
													{t('Подтвердить', 'Confirm')}
												</Button>
												<Button small variant="secondary" onClick={() => setConfirm('')}>
													{t('Отмена', 'Cancel')}
												</Button>
											</div>
										</>
									) : (
										<div className={styles.actions}>
											<Button small variant="secondary" disabled={busy} onClick={() => setConfirm(p.origin)}>
												{t('Отключить обмен', 'Disconnect')}
											</Button>
										</div>
									)}
								</>
							) : (
								<>
									<label>
										{t(
											'Сверенный ключ партнёра Ed25519, 64 символа hex',
											'Verified partner Ed25519 key, 64 hex characters',
										)}
										<input
											autoComplete="off"
											spellCheck={false}
											value={keys[p.origin] ?? ''}
											onChange={(e) => setKeys({...keys, [p.origin]: e.target.value})}
										/>
									</label>
									<div className={styles.actions}>
										<Button
											small
											disabled={busy || !p.allowed || !/^[a-f0-9]{64}$/i.test(keys[p.origin]?.trim() ?? '')}
											onClick={() => load(p)}
										>
											{t('Подтвердить ключ и включить обмен', 'Confirm key and enable sharing')}
										</Button>
									</div>
								</>
							)}
						</article>
					))}
				</>
			)}
			<div className={styles.actions}>
				<Button small variant="secondary" disabled={busy} onClick={() => load()}>
					{t('Обновить состояние', 'Refresh status')}
				</Button>
			</div>
		</div>
	);
}
