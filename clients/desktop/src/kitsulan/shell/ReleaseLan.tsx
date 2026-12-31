// SPDX-License-Identifier: AGPL-3.0-or-later
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import styles from '@app/kitsulan/shell/InstanceChooser.module.css';
import {invoke} from '@tauri-apps/api/core';
import {useRef, useState} from 'react';
import {createPortal} from 'react-dom';

type Peer = {host: string; address: string};
type View = {settings: {enabled: boolean; interface: string; nodes: Peer[]}; interfaces: string[]; found: Peer[]};
type Action =
	| {type: 'read' | 'scan'}
	| {type: 'configure'; enabled: boolean; interface: string}
	| {type: 'pair'; node: Peer; pin: string}
	| {type: 'remove'; node: Peer};
const ru = navigator.language.toLowerCase().startsWith('ru');
const t = (a: string, b: string) => (ru ? a : b);
const title = t('Загрузки по локальной сети', 'Local network downloads');
const key = (n: Peer) => n.host + ' · ' + n.address;
const errors: Record<string, string> = {
	network: t(
		'Проверьте сетевой интерфейс и разрешение на доступ к локальной сети.',
		'Check the interface and local network permissions.',
	),
	certificate: t(
		'Не удалось проверить сертификат. Проверьте card.der и отпечаток.',
		'Could not verify the certificate. Check card.der and the fingerprint.',
	),
	exists: t(
		'Для этого имени и порта уже есть сертификат. Сначала удалите старое сопряжение.',
		'This host and port already have a certificate. Remove the old pairing first.',
	),
	limit: t('Можно добавить до 16 узлов.', 'You can add up to 16 nodes.'),
	invalid: t('Проверьте формат lan.json.', 'Check the format of lan.json.'),
	busy: t('Настройки заняты. Повторите попытку.', 'Settings are busy. Try again.'),
};

export function ReleaseLan({compact = false}: {compact?: boolean}) {
	const dialog = useRef<HTMLDialogElement>(null);
	const [view, setView] = useState<View | null>(null);
	const [busy, setBusy] = useState('');
	const [error, setError] = useState('');
	const [scanned, setScanned] = useState(false);
	const [selected, setSelected] = useState<Peer | null>(null);
	const [removing, setRemoving] = useState<Peer | null>(null);
	const [pin, setPin] = useState('');
	if (!nativeShell) return null;
	const reset = () => {
		setPin('');
		setSelected(null);
		setRemoving(null);
	};
	async function run(action: Action) {
		setBusy(action.type);
		setError('');
		try {
			const next = await invoke<View>('release_lan', {action});
			setView(next);
			setScanned(action.type === 'scan');
			reset();
		} catch (e) {
			if (e !== 'cancelled')
				setError(
					errors[String(e)] ??
						t('Не удалось открыть или сохранить настройки LAN.', 'Could not open or save LAN settings.'),
				);
		} finally {
			setBusy('');
		}
	}
	const enabled = view?.settings.enabled ?? false;
	const iface = view?.settings.interface || view?.interfaces[0] || '';
	const fingerprint = pin.replace(/[:\s]/g, '').toLowerCase();
	const found = view?.found.filter((n) => !view.settings.nodes.some((saved) => key(saved) === key(n))) ?? [];
	return (
		<>
			<button
				type="button"
				className={compact ? styles.lanButton : styles.secondary}
				title={title}
				aria-label={title}
				onClick={() => {
					setView(null);
					reset();
					setScanned(false);
					dialog.current?.showModal();
					void run({type: 'read'});
				}}
			>
				{compact ? 'LAN' : title}
			</button>
			{createPortal(
				<dialog
					ref={dialog}
					className={styles.lanDialog}
					aria-label={title}
					onKeyDown={(event) => event.stopPropagation()}
					onCancel={(event) => {
						if (busy) event.preventDefault();
					}}
				>
					<div className={styles.card}>
						<header className={styles.lanRow}>
							<h2 className={styles.title}>{title}</h2>
							<button
								type="button"
								className={styles.secondary}
								disabled={!!busy}
								onClick={() => dialog.current?.close()}
							>
								{t('Закрыть', 'Close')}
							</button>
						</header>
						<p className={styles.text}>
							{t(
								'Для всех аккаунтов на устройстве. Сопряжённые узлы смогут отдавать публичные релизы и увидят ваш IP и хеш файла. Поиск mDNS виден другим устройствам в сети.',
								'Applies to all accounts on this device. Paired nodes can serve public releases and see your IP and file hash. Other devices can see mDNS queries.',
							)}
						</p>
						{view && (
							<>
								<label className={styles.lanRow}>
									{t('Использовать LAN', 'Use LAN')}
									<input
										type="checkbox"
										checked={enabled}
										disabled={!!busy || (!enabled && !view.interfaces.includes(iface))}
										onChange={(event) => void run({type: 'configure', enabled: event.target.checked, interface: iface})}
									/>
								</label>
								{!view.interfaces.length && (
									<p className={styles.text}>{t('Нет доступных интерфейсов.', 'No interfaces available.')}</p>
								)}
								{(enabled || view.interfaces.length > 0) && (
									<>
										<label className={styles.text}>
											{t('Сетевой интерфейс', 'Network interface')}
											<select
												className={styles.input}
												value={iface}
												disabled={!!busy}
												onChange={(event) => void run({type: 'configure', enabled, interface: event.target.value})}
											>
												{!view.interfaces.includes(iface) && (
													<option disabled value={iface}>
														{iface} · {t('недоступен', 'unavailable')}
													</option>
												)}
												{view.interfaces.map((i) => (
													<option key={i} value={i}>
														{i}
													</option>
												))}
											</select>
										</label>
										<button
											type="button"
											disabled={!enabled || !!busy || !view.interfaces.includes(iface)}
											className={styles.primary}
											onClick={() => void run({type: 'scan'})}
										>
											{busy === 'scan' ? t('Поиск…', 'Scanning…') : t('Найти узлы', 'Find nodes')}
										</button>
									</>
								)}
								{scanned && !found.length && (
									<p className={styles.text} role="status">
										{t('Новых узлов не найдено.', 'No new nodes found.')}
									</p>
								)}
								{!selected &&
									found.map((node) => (
										<div key={key(node)} className={styles.lanRow}>
											<span className={styles.address}>{key(node)}</span>
											<button
												type="button"
												className={styles.secondary}
												disabled={!!busy}
												onClick={() => {
													reset();
													setSelected(node);
													setError('');
												}}
											>
												{t('Сопрячь', 'Pair')}
											</button>
										</div>
									))}
								{selected && (
									<>
										<div className={styles.lanRow}>
											<strong>{key(selected)}</strong>
											<button
												type="button"
												className={styles.secondary}
												disabled={!!busy}
												onClick={() => {
													reset();
													setError('');
												}}
											>
												{t('Назад', 'Back')}
											</button>
										</div>
										<label className={styles.text}>
											{t(
												'Получите отпечаток SHA-256 у владельца узла по независимому каналу. Введите его и выберите публичный сертификат.',
												'Get the SHA-256 fingerprint from the owner through an independent channel. Enter it and select the public certificate.',
											)}
											<input
												className={styles.input}
												value={pin}
												maxLength={128}
												spellCheck={false}
												autoComplete="off"
												disabled={!!busy}
												placeholder="SHA-256"
												onChange={(event) => setPin(event.target.value)}
											/>
										</label>
										<button
											type="button"
											className={styles.primary}
											disabled={!!busy || !/^[a-f0-9]{64}$/.test(fingerprint)}
											onClick={() => void run({type: 'pair', node: selected, pin: fingerprint})}
										>
											{t('Выбрать card.der и проверить', 'Choose card.der and verify')}
										</button>
									</>
								)}
							</>
						)}
						{error && (
							<p role="alert" className={styles.error}>
								{error}
							</p>
						)}
						{view && (
							<>
								<h3 className={styles.found}>
									{t('Сопряжённые узлы', 'Paired nodes')} · {view.settings.nodes.length}/16
								</h3>
								{view.settings.nodes.map((node) => (
									<div key={key(node)} className={styles.lanRow}>
										<span className={styles.address}>{key(node)}</span>
										{removing === node ? (
											<div className={styles.actions}>
												<button
													type="button"
													className={styles.secondary}
													disabled={!!busy}
													onClick={() => setRemoving(null)}
												>
													{t('Отмена', 'Cancel')}
												</button>
												<button
													type="button"
													className={styles.secondary}
													disabled={!!busy}
													onClick={() => void run({type: 'remove', node})}
												>
													{t('Удалить сопряжение', 'Unpair')}
												</button>
											</div>
										) : (
											<button
												type="button"
												className={styles.secondary}
												disabled={!!busy}
												onClick={() => {
													reset();
													setRemoving(node);
												}}
											>
												{t('Удалить', 'Remove')}
											</button>
										)}
									</div>
								))}
								<p className={styles.text}>
									{t('Изменения действуют со следующей загрузки.', 'Changes apply to the next download.')}
								</p>
							</>
						)}
					</div>
				</dialog>,
				document.body,
			)}
		</>
	);
}
