// SPDX-License-Identifier: AGPL-3.0-or-later
// Торренты сообщения, которые сводит трекер сообщества (Р357): по строке на торрент — имя, размер и
// действия. `.torrent`-вложение — скачать тот же файл с трекером сообщества первым; magnet-ссылка —
// открыть в торрент-клиенте или скопировать только идентификаторы раздачи. Узел только знакомит участников:
// байты идут между ними.

import type {Message} from '@app/features/messaging/models/MessagingMessage';
import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import {Button} from '@app/features/ui/button/Button';
import * as TextCopyCommands from '@app/features/ui/commands/TextCopyCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import {openExternalUrl} from '@app/features/ui/utils/NativeUtils';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import {confirmPersonalTorrent} from '@app/kitsulan/torrents/PersonalTorrent';
import {shareMagnet} from '@app/kitsulan/torrents/ShareMagnet';
import {
	magnetWithTracker,
	swarmPass,
	type TrackedTorrent,
	torrentsOf,
	trackedTorrentUrl,
} from '@app/kitsulan/torrents/TrackedTorrents';
import styles from '@app/kitsulan/torrents/TrackedTorrents.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {MagnetIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';

const TRACKER = msg({
	message: 'Community tracker',
	comment:
		'Label on a torrent in a message (KitsuLAN): the server introduces people downloading this torrent to each other.',
});
const TRACKER_HINT = msg({
	message:
		'The server introduces members who download this torrent to each other. It keeps and serves none of the files: they go between members.',
	comment: 'Tooltip on the community tracker label of a torrent in a message (KitsuLAN).',
});
const SUMMARY = msg({
	message: '{count, plural, one {# file} other {# files}}, {size}',
	comment: 'Torrent in a message (KitsuLAN): how many files the torrent has and their total size.',
});
const DOWNLOAD = msg({
	message: 'Download .torrent with the community tracker',
	comment:
		'Button on a .torrent file in a message (KitsuLAN): downloads the same .torrent with the community tracker added first.',
});
const OPEN = msg({
	message: 'Open with the community tracker',
	comment: 'Button on a magnet link in a message (KitsuLAN): opens it in the torrent client with the community tracker added.',
});
const COPY = msg({
	message: 'Copy magnet link',
	comment: 'Button on a magnet link in a message (KitsuLAN): copies only the torrent hashes.',
});
const FAILED = msg({
	message: 'Could not reach the community tracker. Try again later.',
	comment: 'Error toast (KitsuLAN): the swarm pass for the community tracker could not be obtained.',
});

const shortHash = (torrent: TrackedTorrent): string => (torrent.v1 ?? torrent.v2 ?? '').slice(0, 12);

export const TrackedTorrentsBlock = observer(({message}: {message: Message}) => {
	const torrents = torrentsOf(message.id);
	const channelId = message.channelId;
	if (torrents.length === 0) return null;
	return (
		<div className={styles.list} data-flx="kitsulan.tracked-torrents">
			{torrents.map((torrent) => (
				<TorrentRow
					key={torrent.v1 ?? torrent.v2}
					torrent={torrent}
					channelId={channelId}
					content={message.content}
				/>
			))}
		</div>
	);
});

const TorrentRow = observer(
	({torrent, channelId, content}: {torrent: TrackedTorrent; channelId: string; content: string}) => {
		const {i18n} = useLingui();
		const locale = getFormattingLocale();
		const failed = () => {
			ToastCommands.error(i18n._(FAILED));
		};

		const download = (current: () => boolean) =>
			swarmPass(channelId, torrent)
				.then((pass) => {
					if (!current()) return;
					const url = trackedTorrentUrl(pass, torrent);
					if (url === null) return;
					const link = document.createElement('a');
					link.href = url;
					link.rel = 'noopener noreferrer';
					link.click();
				})
				.catch(failed);

		const open = (current: () => boolean) =>
			swarmPass(channelId, torrent)
				.then(async (pass) => {
					if (current()) await openExternalUrl(magnetWithTracker(pass, torrent, content));
				})
				.catch(failed);

		const share = shareMagnet(torrent);
		const personal = () =>
			confirmPersonalTorrent(i18n, torrent.attachment === null ? open : download);

		return (
			<div className={styles.row}>
				<div className={styles.header}>
					<MagnetIcon size={18} weight="bold" className={styles.icon} />
					<span className={styles.name} title={torrent.name}>
						{torrent.name !== '' ? torrent.name : shortHash(torrent)}
					</span>
					<Tooltip text={i18n._(TRACKER_HINT)}>
						<span className={styles.badge}>{i18n._(TRACKER)}</span>
					</Tooltip>
				</div>
				{torrent.sizeBytes > 0 && (
					<div className={styles.summary}>
						{i18n._(SUMMARY, {count: torrent.fileCount, size: formatFileSize(locale, torrent.sizeBytes)})}
					</div>
				)}
				<div className={styles.actions}>
					<Button variant="secondary" small onClick={personal}>
						{i18n._(torrent.attachment === null ? OPEN : DOWNLOAD)}
					</Button>
					{share !== null && (
						<Button variant="secondary" small onClick={() => void TextCopyCommands.copy(i18n, share)}>
							{i18n._(COPY)}
						</Button>
					)}
				</div>
			</div>
		);
	},
);
