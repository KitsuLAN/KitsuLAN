// SPDX-License-Identifier: AGPL-3.0-or-later
// Канал «Релизы» (Р307) — вместо поля ввода: обычных сообщений в нём нет, версии публикуют окном.

import type {Channel} from '@app/features/channel/models/Channel';
import Permission from '@app/features/permissions/state/Permission';
import {Button} from '@app/features/ui/button/Button';
import {currentPublicFiles} from '@app/kitsulan/instance/InstanceFiles';
import {openReleaseMirrorsModal} from '@app/kitsulan/releases/ReleaseMirrorsModal';
import {openReleasePublishModal} from '@app/kitsulan/releases/ReleasePublishModal';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {PackageIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';

const HERE = msg({
	message: 'Releases are published here. Anyone with the link downloads their files, even without an account.',
	comment: 'Bar instead of the message box in a release channel (KitsuLAN).',
});
const OFF = msg({
	message: 'Public files are turned off on this server.',
	comment: 'Bar in a release channel (KitsuLAN) when the server administrator has not enabled public files.',
});
const NEW_RELEASE = msg({message: 'New release', comment: 'Button in a release channel (KitsuLAN): publish a release.'});
const MIRRORS = msg({message: 'Mirrors', comment: 'Button in a release channel (KitsuLAN): open the list of mirrors.'});

export const ReleaseComposer = observer(({channel}: {channel: Channel}) => {
	const {i18n} = useLingui();
	const enabled = currentPublicFiles();
	const canPublish = enabled && Permission.can(Permissions.PUBLISH_FILES, channel);
	return (
		<div className={styles.composer}>
			<span>{i18n._(enabled ? HERE : OFF)}</span>
			{canPublish && (
				<div className={styles.actions}>
					<Button variant="secondary" small onClick={() => openReleaseMirrorsModal(channel.id)}>
						{i18n._(MIRRORS)}
					</Button>
					<Button small leftIcon={<PackageIcon />} onClick={() => openReleasePublishModal(channel.id)}>
						{i18n._(NEW_RELEASE)}
					</Button>
				</div>
			)}
		</div>
	);
});
