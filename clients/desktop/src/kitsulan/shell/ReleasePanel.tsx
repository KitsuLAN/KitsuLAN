// SPDX-License-Identifier: AGPL-3.0-or-later
import styles from '@app/kitsulan/shell/KitsulanShell.module.css';
import downloads from '@app/kitsulan/shell/ShellReleases';
import {useState, useSyncExternalStore} from 'react';

function bytes(n: number, ru: boolean) {
	const units = ru ? ['Б', 'КиБ', 'МиБ', 'ГиБ'] : ['B', 'KiB', 'MiB', 'GiB'];
	const i = Math.min(3, Math.floor(Math.log2(Math.max(1, n)) / 10));
	return n === 0
		? '0 ' + units[0]
		: (n / 1024 ** i).toLocaleString(ru ? 'ru' : 'en', {maximumFractionDigits: 2}) + ' ' + units[i];
}

export function ReleasePanel({slot}: {slot: string}) {
	const item = useSyncExternalStore(downloads.subscribe, downloads.snapshot);
	const [collapsed, setCollapsed] = useState<string | null>(null);
	if (!item || item.slot !== slot) return null;
	const {id, ru, name, size, done, details, result, cancelling} = item;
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
	const status = cancelling
		? t('Отмена…', 'Cancelling…')
		: complete
			? t('Загрузка завершена', 'Download complete')
			: (labels[result ?? details.phase] ?? t('Ошибка загрузки', 'Download failed'));
	const percent = complete ? 100 : Math.min(100, Math.floor((done * 100) / size));
	const saved = result === 'patch' && details.charged !== null ? Math.max(0, size - details.charged) : 0;
	const folded = collapsed === id;
	return (
		<aside className={styles.releasePanel} aria-label={t('Загрузки', 'Downloads')}>
			<div className={styles.releaseRow}>
				<button type="button" aria-expanded={!folded} onClick={() => setCollapsed(folded ? null : id)}>
					<span aria-hidden="true">{folded ? '▸' : '▾'}</span> <span role="status">{status}</span>
				</button>
				<strong>{percent}%</strong>
				{result && (
					<button type="button" aria-label={t('Закрыть', 'Close')} onClick={() => downloads.dismiss()}>
						×
					</button>
				)}
			</div>
			<progress value={done} max={size} aria-label={t('Готово', 'Progress')} />
			{!folded && (
				<>
					<div className={styles.releaseRow}>
						<bdi title={name}>{name}</bdi>
						<span>
							{fmt(done)} / {fmt(size)}
						</span>
					</div>
					{details.sources.map((s) => (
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
					{!result && (
						<button type="button" disabled={cancelling} onClick={() => downloads.stop()}>
							{t('Отменить загрузку', 'Cancel download')}
						</button>
					)}
				</>
			)}
		</aside>
	);
}
