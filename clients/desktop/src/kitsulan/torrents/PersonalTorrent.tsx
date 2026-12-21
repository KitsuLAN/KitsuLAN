// SPDX-License-Identifier: AGPL-3.0-or-later
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import {modal, push} from '@app/features/ui/commands/ModalCommands';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

const TITLE = msg`Use your personal torrent pass?`;
const BODY = msg`Other peers can see your IP address. The torrent or magnet link includes a personal pass that can grant access to other files for up to 30 days. Do not share it. The original trackers may also receive your IP address.`;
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
