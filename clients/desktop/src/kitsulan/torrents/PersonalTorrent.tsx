// SPDX-License-Identifier: AGPL-3.0-or-later
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import {modal, push} from '@app/features/ui/commands/ModalCommands';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

const TITLE = msg`Use your personal torrent pass?`;
const BODY = msg`Other peers and trackers can see your IP address. This personal pass is only for this torrent. It stays valid until revoked unless the server sets an expiry date. Do not share the exported file or link.`;
const CONTINUE = msg`Continue with personal pass`;

export function confirmPersonalTorrent(i18n: I18n, onConfirm: () => Promise<void>): void {
	push(
		modal(() => (
			<ConfirmModal
				title={i18n._(TITLE)}
				description={i18n._(BODY)}
				primaryText={i18n._(CONTINUE)}
				onPrimary={() => onConfirm()}
			/>
		)),
	);
}
