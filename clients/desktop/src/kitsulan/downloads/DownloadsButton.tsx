// SPDX-License-Identifier: AGPL-3.0-or-later
// Загрузки у области пользователя, рядом с настройками (Р304): кнопка видна, пока в списке что-то есть,
// под значком — общий ход. По нажатию — панель: ход каждой загрузки, пауза, продолжение, сохранение на
// диск, удаление.

import {PAUSE_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import FocusRing from '@app/features/ui/focus_ring/FocusRing';
import {Popout} from '@app/features/ui/popover/PopoverPopout';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import ReleaseDownloads from '@app/kitsulan/downloads/ReleaseDownloads';
import Downloads, {type DownloadItem} from '@app/kitsulan/downloads/Downloads';
import styles from '@app/kitsulan/downloads/Downloads.module.css';
import type {I18n, MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {DownloadSimpleIcon, FloppyDiskIcon, PauseIcon, PlayIcon, XIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observer} from 'mobx-react-lite';
import {useEffect} from 'react';

// Те же строки, что у панели загрузок Fluxer (`NativeDownloads.tsx`).
export const DOWNLOADS = msg({
	message: 'Downloads',
	comment: 'Heading of the downloads panel.',
});
const PROGRESS = msg({
	message: '{done} of {total}',
	comment: 'Download progress, e.g. "1.2 GB of 2 GB". Preserve {done} and {total}; they are inserted by code.',
});
const SPEED = msg({
	message: '{done} of {total} · {speed}/s',
	comment:
		'Download progress with speed, e.g. "1.2 GB of 2 GB · 12 MB/s". Preserve {done}, {total} and {speed}; they are inserted by code.',
});
const PAUSED = msg({
	message: 'Paused · {done} of {total}',
	comment: 'A paused download. Preserve {done} and {total}; they are inserted by code.',
});
const DONE = msg({
	message: 'Downloaded · {total}',
	comment: 'A finished download, ready to be saved to disk. Preserve {total}; it is inserted by code.',
});
const WAITING_PASS = msg({
	message: 'Renewing access to the file…',
	comment: 'A download waits for a new access pass from the server.',
});
const WAITING_SWARM = msg({
	message: 'The server is fetching the file from the swarm…',
	comment: 'A download waits: the server has no copy of the file and gathers it from other peers first.',
});
const WAITING = msg({
	message: 'Waiting for the server…',
	comment: 'A download waits for the server to answer again.',
});
const NO_SPACE = msg({
	message: 'Not enough browser storage for this file',
	comment: 'A download could not start: the browser storage has no room for the whole file.',
});
const SWARM_ONLY = msg({
	message: 'The server has no copy — download it as a torrent',
	comment: 'A download failed: the server keeps no copy of the file and nobody seeds it to the server.',
});
const NOT_FOUND = msg({
	message: 'The file is no longer on the server',
	comment: 'A download failed: the server has no such file any more (deleted or never uploaded there).',
});
const NO_ACCESS = msg({
	message: 'No access to this file',
	comment: 'A download failed: the server refused the access pass for this file.',
});
const FAILED = msg({
	message: 'Download failed',
	comment: 'A download failed for another reason.',
});
const RESUME = msg({message: 'Resume download', comment: 'Button: resume a paused or failed download.'});
const SAVE = msg({message: 'Save to disk', comment: 'Button: save a finished download to a file on disk.'});
const REMOVE = msg({
	message: 'Delete download',
	comment:
		'Button: stop a download, remove it from the downloads panel and free its browser storage; a file already saved to disk stays.',
});
const SAVE_FAILED = msg({
	message: 'Could not save the file',
	comment: 'Error toast: a finished download could not be written to disk.',
});

function status(i18n: I18n, item: DownloadItem): {text: string; problem: boolean} {
	const locale = getFormattingLocale();
	const size = (bytes: number) => formatFileSize(locale, Math.round(bytes));
	const sizes = {done: size(item.verified), total: size(item.meta.size)};
	const text = (descriptor: MessageDescriptor, values?: Record<string, string>) => i18n._(descriptor, values);

	switch (item.state) {
		case 'running':
			return {
				text: item.rate > 0 ? text(SPEED, {...sizes, speed: size(item.rate)}) : text(PROGRESS, sizes),
				problem: false,
			};
		case 'waiting':
			if (item.reason === 'passport') return {text: text(WAITING_PASS), problem: false};
			if (item.reason === 'recalling' || item.reason === 'waiting_for_seeders') {
				return {text: text(WAITING_SWARM), problem: false};
			}
			return {text: text(WAITING), problem: false};
		case 'paused':
			return {text: text(PAUSED, sizes), problem: false};
		case 'done':
			return {text: text(DONE, {total: sizes.total}), problem: false};
		case 'failed':
			if (item.reason === 'no_space') return {text: text(NO_SPACE), problem: true};
			if (item.reason === 'swarm_only') return {text: text(SWARM_ONLY), problem: true};
			if (item.reason === 'not_found') return {text: text(NOT_FOUND), problem: true};
			if (item.reason === 'passport_forbidden' || item.reason === 'passport_invalid') {
				return {text: text(NO_ACCESS), problem: true};
			}
			return {text: text(FAILED), problem: true};
	}
}

const Row = observer(({item}: {item: DownloadItem}) => {
	const {i18n} = useLingui();
	const {hex, name, size} = item.meta;
	const share = size === 0 ? 1 : item.verified / size;
	const {text, problem} = status(i18n, item);
	const save = () =>
		Downloads.save(hex).catch((error: unknown) => {
			console.warn('[kitsulan] загрузка не сохранена', error);
			ToastCommands.error(i18n._(SAVE_FAILED));
		});
	const resume = () => Downloads.resume(hex).catch((error: unknown) => console.warn('[kitsulan] загрузка', error));
	const action = (label: MessageDescriptor, onClick: () => void, icon: React.ReactNode, flx: string) => (
		<button
			type="button"
			className={styles.action}
			onClick={onClick}
			aria-label={i18n._(label)}
			title={i18n._(label)}
			data-flx={`kitsulan.downloads.${flx}`}
		>
			{icon}
		</button>
	);

	return (
		<div className={styles.item} data-flx="kitsulan.downloads.item">
			<span className={styles.name} title={name}>
				{name}
			</span>
			<div className={styles.actions}>
				{item.state === 'done' && action(SAVE, save, <FloppyDiskIcon size={16} />, 'save')}
				{(item.state === 'running' || item.state === 'waiting') &&
					action(PAUSE_DESCRIPTOR, () => Downloads.pause(hex), <PauseIcon size={16} />, 'pause')}
				{(item.state === 'paused' || item.state === 'failed') && action(RESUME, resume, <PlayIcon size={16} />, 'resume')}
				{action(REMOVE, () => Downloads.remove(hex), <XIcon size={16} />, 'remove')}
			</div>
			<div className={styles.bar}>
				<div
					className={clsx(
						styles.barFill,
						item.state === 'done' && styles.done,
						(item.state === 'paused' || item.state === 'failed') && styles.stopped,
					)}
					style={{width: `${Math.min(100, share * 100)}%`}}
				/>
			</div>
			<span className={clsx(styles.status, problem && styles.problem)}>{text}</span>
		</div>
	);
});

const ReleaseRow = observer(() => {
	const {i18n} = useLingui();
	const item = ReleaseDownloads.active;
	if (!item) return null;
	const locale = getFormattingLocale();
	const label = i18n._(msg`Cancel release download`);
	return (
		<div className={styles.item}>
			<span className={styles.name} title={item.name}>{item.name}</span>
			<div className={styles.actions}>
				<button type="button" className={styles.action} disabled={item.cancelling}
					title={label} aria-label={label} onClick={ReleaseDownloads.cancel}>
					<XIcon size={16} />
				</button>
			</div>
			<div className={styles.bar}>
				<div className={styles.barFill} style={{width: `${100 * item.done / item.size}%`}} />
			</div>
			<span className={styles.status}>
				{item.cancelling ? i18n._(msg`Cancelling download…`) :
					item.done === item.size ? i18n._(msg`Verifying file…`) :
					i18n._(PROGRESS, {done: formatFileSize(locale, item.done), total: formatFileSize(locale, item.size)})}
			</span>
		</div>
	);
});

const Panel = observer(() => {
	const {i18n} = useLingui();
	return (
		<div className={styles.panel} role="dialog" aria-label={i18n._(DOWNLOADS)} data-flx="kitsulan.downloads.panel">
			<div className={styles.title}>{i18n._(DOWNLOADS)}</div>
			<ReleaseRow />
			{Downloads.list.map((item) => (
				<Row key={item.meta.hex} item={item} />
			))}
		</div>
	);
});

interface DownloadsButtonProps {
	readonly buttonClass: string;
	readonly iconClass: string;
}

export const DownloadsButton = observer(({buttonClass, iconClass}: DownloadsButtonProps) => {
	const {i18n} = useLingui();
	useEffect(() => Downloads.load(), []);
	const native = ReleaseDownloads.active;
	if (!native && Downloads.items.size === 0) return null;

	const active = Downloads.list.filter((item) => item.state === 'running' || item.state === 'waiting');
	const total = active.reduce((sum, item) => sum + item.meta.size, native?.size ?? 0);
	const done = active.reduce((sum, item) => sum + item.verified, native?.done ?? 0);

	return (
		<Popout
			uniqueId="kitsulan-downloads"
			render={() => <Panel />}
			position="top"
			offsetMainAxis={12}
			tooltip={i18n._(DOWNLOADS)}
			data-flx="kitsulan.downloads.popout"
		>
			<FocusRing offset={-2} data-flx="kitsulan.downloads.focus-ring">
				<button
					type="button"
					className={clsx(buttonClass, styles.button)}
					aria-label={i18n._(DOWNLOADS)}
					data-flx="kitsulan.downloads.button"
				>
					<DownloadSimpleIcon className={iconClass} weight={(native !== null || active.length > 0) ? 'bold' : 'regular'} />
					{(native !== null || active.length > 0) && (
						<span className={styles.meter}>
							<span
								className={styles.meterFill}
								style={{display: 'block', width: `${total === 0 ? 0 : (done / total) * 100}%`}}
							/>
						</span>
					)}
				</button>
			</FocusRing>
		</Popout>
	);
});
