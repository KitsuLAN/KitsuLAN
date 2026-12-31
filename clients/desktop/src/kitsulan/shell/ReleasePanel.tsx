// SPDX-License-Identifier: AGPL-3.0-or-later
import styles from '@app/kitsulan/shell/KitsulanShell.module.css';
import downloads from '@app/kitsulan/shell/ShellReleases';
import type {Entry} from './ReleaseQueueStorage';
import {useState, useSyncExternalStore} from 'react';

function bytes(n: number, ru: boolean) {
	const units = ru ? ['Б', 'КиБ', 'МиБ', 'ГиБ'] : ['B', 'KiB', 'MiB', 'GiB'];
	const i = Math.min(3, Math.floor(Math.log2(Math.max(1, n)) / 10));
	return n === 0
		? '0 ' + units[0]
		: (n / 1024 ** i).toLocaleString(ru ? 'ru' : 'en', {maximumFractionDigits: 2}) + ' ' + units[i];
}

export function ReleasePanel({slot, center = false, toggle}: {slot: string; center?: boolean; toggle?: () => void}) {
	const items = useSyncExternalStore(downloads.subscribe, downloads.snapshot).filter((p) => p.slot === slot);
	const item =
		items.find((p) => ['running', 'pausing', 'cancelling'].includes(p.status)) ??
		items.find((p) => !p.result) ??
		items[0];
	const [collapsed, setCollapsed] = useState<string | null>(null);
	if (center && toggle) {
		const history = downloads.history(slot);
		return <ReleaseCenter slot={slot} toggle={toggle} history={history}
			count={items.filter((p) => !p.result).length}
			ru={item?.ru ?? history[0]?.file.ru ?? navigator.language.toLowerCase().startsWith('ru')} />;
	}
	if (!item) return null;
	const {id, ru, name, size, done, details, result} = item;
	const t = (a: string, b: string) => (ru ? a : b);
	const fmt = (n: number) => bytes(n, ru);
	const labels: Record<string, string> = {
		waiting: t('Выбор файла', 'Choosing file'),
		planning: t('Сравнение источников', 'Comparing sources'),
		discovery: t('Поиск в LAN', 'Searching LAN'),
		lan: t('Загрузка по LAN', 'LAN download'),
		origin: t('Загрузка с сервера', 'Server download'),
		patch: t('Сборка из KND1', 'Applying KND1'),
		verify: t('Проверка файла', 'Verifying file'),
		cancelled: t('Загрузка отменена', 'Cancelled'),
		stale: t('Версия уже актуальна', 'Already up to date'),
		exists: t('Файл уже существует', 'File already exists'),
		integrity: t('Ошибка проверки файла', 'Verification failed'),
		busy: t('Загрузчик занят', 'Downloader busy'),
	};
	const complete = result === 'full' || result === 'patch';
	const queue = items.filter((p) => !p.result);
	const waiting = queue.filter((p) => p.status === 'queued' || p.status === 'paused');
	const onlyQueue = waiting.includes(item);
	const status =
		item.status === 'paused'
			? t('На паузе', 'Paused')
			: item.status === 'queued'
				? t('В очереди', 'Queued')
				: item.status === 'pausing'
					? t('Ставим на паузу…', 'Pausing…')
					: item.status === 'cancelling'
						? t('Отмена…', 'Cancelling…')
						: complete
							? t('Загрузка завершена', 'Download complete')
							: (labels[result ?? details.phase] ?? t('Ошибка загрузки', 'Download failed'));
	const percent = complete ? 100 : Math.min(100, Math.floor((done * 100) / size));
	const saved = result === 'patch' && details.charged !== null ? Math.max(0, size - details.charged) : 0;
	const folded = collapsed === slot;
	return (
		<aside className={styles.releasePanel} aria-label={t('Загрузки', 'Downloads')}>
			<div className={styles.releaseRow}>
				<button type="button" aria-expanded={!folded} onClick={() => setCollapsed(folded ? null : slot)}>
					<span aria-hidden="true">{folded ? '▸' : '▾'}</span> <span role="status">{status}</span>
				</button>
				<strong>{onlyQueue ? t('Очередь', 'Queue') + ' · ' + waiting.length : percent + '%'}</strong>
				{toggle && <button type="button" onClick={toggle}>{t('История', 'History')}</button>}
				{result && (
					<button type="button" aria-label={t('Закрыть', 'Close')} onClick={() => downloads.dismiss(id)}>
						×
					</button>
				)}
			</div>
			{!onlyQueue && <progress value={done} max={size} aria-label={t('Готово', 'Progress')} />}
			{!folded && (
				<>
					{!onlyQueue && (
						<div className={styles.releaseRow}>
							<bdi title={name}>{name}</bdi>
							<span>
								{fmt(done)} / {fmt(size)}
							</span>
						</div>
					)}
					{!onlyQueue &&
						details.sources.map((s) => (
							<div key={s.kind + s.label} className={styles.releaseSource}>
								<div className={styles.releaseRow}>
									<bdi title={s.label}>
										{s.kind === 'lan' ? 'LAN' : s.kind === 'patch' ? 'KND1' : t('Сервер', 'Server')} · {s.label}
									</bdi>
									<strong
										title={
											s.kind === 'patch'
												? t('Средняя скорость сборки', 'Average assembly speed')
												: t('Средняя скорость', 'Average speed')
										}
									>
										{s.kind === 'patch' && !s.failed && t('Сборка ', 'Assembly ')}
										{s.failed ? t('Недоступен', 'Unavailable') : s.bps ? fmt(s.bps) + t('/с', '/s') : '—'}
									</strong>
								</div>
								<small>
									{s.kind === 'patch' ? t('Собрано из патча', 'Reconstructed from patch') : t('Получено', 'Received')} ·{' '}
									{fmt(s.bytes)}
								</small>
							</div>
						))}
					{saved > 0 && (
						<div className={styles.releaseSavings}>
							<strong>
								{t('Экономия с KND1', 'KND1 savings')} ≈ {fmt(saved)} ·{' '}
								{((100 * saved) / size).toLocaleString(ru ? 'ru' : 'en', {maximumFractionDigits: 1})}%
							</strong>
							<small>
								{t('Патч и учтённые метаданные', 'Patch and accounted metadata')} ≈ {fmt(details.charged!)}
							</small>
						</div>
					)}
					{['running', 'pausing', 'cancelling'].includes(item.status) && (
						<div className={styles.releaseRow}>
							<button
								type="button"
								disabled={item.status !== 'running' || ['verify', 'waiting'].includes(details.phase)}
								onClick={() => downloads.pause(id)}
							>
								{t('Пауза', 'Pause')}
							</button>
							<button type="button" disabled={item.status === 'cancelling'} onClick={() => downloads.stop(id)}>
								{t('Отменить загрузку', 'Cancel download')}
							</button>
						</div>
					)}
					{!onlyQueue && waiting.length > 0 && (
						<strong>
							{t('Очередь', 'Queue')} · {waiting.length}
						</strong>
					)}
					{waiting.some((p) => p.restored && p.status === 'paused') && (
						<small>
							{t(
								'Восстановлено из очереди. Нажмите «Продолжить», чтобы проверить кеш и выбрать место сохранения. «Убрать» оставит кеш на диске.',
								'Restored from the queue. Resume to check the cache and choose a destination. Remove keeps cached data.',
							)}
						</small>
					)}
					{waiting.map((p) => (
						<div key={p.id} className={styles.releaseSource}>
							<div className={styles.releaseRow}>
								<bdi title={p.name}>{p.name}</bdi>
								<small>
									{p.status === 'paused' && (
										<>{p.restored ? t('Восстановлено', 'Restored') : t('На паузе', 'Paused')} · </>
									)}
									{p.done ? fmt(p.done) + ' / ' : ''}
									{fmt(p.size)}
								</small>
							</div>
							<div className={styles.releaseControls}>
								<select
									aria-label={t('Приоритет', 'Priority') + ' · ' + p.name}
									value={p.priority}
									onChange={(e) => downloads.priority(p.id, Number(e.target.value))}
								>
									<option value="1">{t('Высокий', 'High')}</option>
									<option value="0">{t('Обычный', 'Normal')}</option>
									<option value="-1">{t('Низкий', 'Low')}</option>
								</select>
								<button
									type="button"
									onClick={() => (p.status === 'paused' ? downloads.resume(p.id) : downloads.pause(p.id))}
								>
									{p.status === 'paused' ? t('Продолжить', 'Resume') : t('Пауза', 'Pause')}
								</button>
								<button type="button" onClick={() => downloads.stop(p.id)}>
									{p.restored ? t('Убрать', 'Remove') : t('Отменить', 'Cancel')}
								</button>
							</div>
						</div>
					))}
				</>
			)}
		</aside>
	);
}

function ReleaseCenter({slot, toggle, history, count, ru}: {
	slot: string; toggle: () => void; history: Entry[]; count: number; ru: boolean;
}) {
	const [confirm, setConfirm] = useState(false);
	const t = (a: string, b: string) => ru ? a : b;
	return (
		<aside className={styles.releasePanel} aria-label={t('Загрузки', 'Downloads')}>
			<div className={styles.releaseRow}>
				<strong>{t('Загрузки', 'Downloads')}</strong>
				{count > 0 && <button type="button" onClick={toggle}>{t('К очереди', 'Queue')} · {count}</button>}
				<button type="button" onClick={toggle} aria-label={t('Закрыть', 'Close')}>×</button>
			</div>
			<small>{history.length ? t('Последние 30 загрузок на устройстве', 'Last 30 downloads on this device')
				: t('История загрузок пуста', 'No download history')}</small>
			{history.length > 0 && (
				<div className={styles.releaseControls}>
					{confirm && <small>{t('Файлы и кеш останутся на диске.', 'Files and cache will stay on disk.')}</small>}
					<button type="button" onClick={() => {
						if (confirm) downloads.clearHistory(slot);
						setConfirm(!confirm);
					}}>
						{confirm ? t('Подтвердить', 'Confirm') : t('Очистить историю', 'Clear history')}
					</button>
					{confirm && <button type="button" onClick={() => setConfirm(false)}>{t('Отмена', 'Cancel')}</button>}
				</div>
			)}
			{history.map((entry) => <HistoryRow key={entry.id} entry={entry} ru={ru} toggle={toggle} />)}
		</aside>
	);
}

function HistoryRow({entry, ru, toggle}: {entry: Entry; ru: boolean; toggle: () => void}) {
	const [size, setSize] = useState<number | null>(null);
	const [busy, setBusy] = useState(false);
	const [confirm, setConfirm] = useState(false);
	const [error, setError] = useState('');
	const t = (a: string, b: string) => ru ? a : b;
	const results = {
		full: t('Скачано', 'Downloaded'), patch: t('Обновлено · KND1', 'Updated · KND1'),
		stale: t('Актуально', 'Up to date'), exists: t('Файл существует', 'File exists'),
		integrity: t('Ошибка проверки', 'Verification failed'), failed: t('Ошибка', 'Failed'),
		busy: t('Загрузчик занят', 'Busy'), cancelled: t('Отменено', 'Cancelled'),
	};
	const pending = downloads.hasPending(entry);
	const cache = async (clear: boolean) => {
		setBusy(true);
		setConfirm(false);
		setError('');
		try {
			setSize(await downloads.cache(entry, clear));
		} catch (reason) {
			setError(reason === 'busy' ? t('Дождитесь окончания передачи.', 'Wait for the transfer to finish.')
				: t('Кеш недоступен.', 'Cache unavailable.'));
		} finally {
			setBusy(false);
		}
	};
	return (
		<div className={styles.releaseSource}>
			<div className={styles.releaseRow}>
				<bdi title={entry.file.name}>{entry.file.name}</bdi>
				<small>{bytes(entry.file.size, ru)}</small>
			</div>
			<small>{results[entry.result]} · {new Date(entry.at).toLocaleString(ru ? 'ru' : 'en', {dateStyle:'short', timeStyle:'short'})}</small>
			<div className={styles.releaseControls}>
				{!['full', 'patch', 'stale'].includes(entry.result) && (
					<button type="button" disabled={pending || busy} onClick={() => {
						if (downloads.retry(entry)) toggle();
						else setError(t('Не удалось добавить в очередь.', 'Could not queue download.'));
					}}>{pending ? t('В очереди', 'Queued') : t('Повторить', 'Retry')}</button>
				)}
				{!confirm && <button type="button" disabled={busy || pending} onClick={() => void cache(false)}>
					{t('Кеш', 'Cache')} · {busy ? '…' : size === null ? t('Проверить', 'Check') : bytes(size, ru)}
				</button>}
				{!!size && !pending && !busy && (
					<>
						{confirm && <small>{t('Удалить данные докачки этого файла?', 'Delete resume data for this file?')}</small>}
						<button type="button" onClick={() => confirm ? void cache(true) : setConfirm(true)}>
							{confirm ? t('Удалить', 'Delete') : t('Очистить кеш', 'Clear cache')}
						</button>
					</>
				)}
				{confirm && <button type="button" onClick={() => setConfirm(false)}>{t('Отмена', 'Cancel')}</button>}
			</div>
			{error && <small role="alert">{error}</small>}
		</div>
	);
}
