// SPDX-License-Identifier: AGPL-3.0-or-later
// Кнопка «Скачать торрентом» в карточке большого файла (Ш6б) — рядом с «Скачать».

import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import {downloadTorrent, hasTorrent} from '@app/kitsulan/files/Torrent';
import {confirmPersonalTorrent} from '@app/kitsulan/torrents/PersonalTorrent';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {MagnetIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';

export const DOWNLOAD_TORRENT = msg`Server or torrent…`;
export const TORRENT_FAILED = msg`Could not get the torrent of this file`;

interface TorrentButtonProps {
	readonly attachment: {readonly url: string | null; readonly size: number; readonly filename: string};
	readonly onServer: () => Promise<void>;
	readonly className: string;
	readonly iconSize: number | string;
}

export const TorrentButton = observer(({attachment, onServer, className, iconSize}: TorrentButtonProps) => {
	const {i18n} = useLingui();
	if (!hasTorrent(attachment)) return null;
	const download = (event: React.MouseEvent) => {
		event.preventDefault();
		event.stopPropagation();
		confirmPersonalTorrent(
			i18n,
			(current) =>
				downloadTorrent(attachment, current).catch(() => {
					ToastCommands.error(i18n._(TORRENT_FAILED));
				}),
			onServer,
		);
	};
	return (
		<Tooltip text={i18n._(DOWNLOAD_TORRENT)} data-flx="kitsulan.torrent-button.tooltip">
			<button
				type="button"
				onClick={download}
				className={className}
				aria-label={i18n._(DOWNLOAD_TORRENT)}
				data-flx="kitsulan.torrent-button"
			>
				<MagnetIcon size={iconSize} weight="bold" />
			</button>
		</Tooltip>
	);
});
