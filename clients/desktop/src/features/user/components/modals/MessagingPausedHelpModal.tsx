// SPDX-License-Identifier: AGPL-3.0-or-later

import {GenericErrorModal} from '@app/features/app/components/alerts/GenericErrorModal';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {TEXT_DID_NOT_GO_THROUGH_DESCRIPTOR} from '@app/features/user/utils/MessagingPausedHelp';
import {useLingui} from '@lingui/react/macro';

function MessagingPausedHelpModal() {
	const {i18n} = useLingui();
	return (
		<GenericErrorModal
			title={i18n._(TEXT_DID_NOT_GO_THROUGH_DESCRIPTOR)}
			message={
				i18n.locale.startsWith('ru')
					? 'Обратитесь к администратору этого инстанса. Не передавайте пароли или коды подтверждения.'
					: 'Contact the administrator of this instance. Never share passwords or verification codes.'
			}
		/>
	);
}

export function openMessagingPausedHelpModal(): void {
	ModalCommands.push(
		modal(() => (
			<MessagingPausedHelpModal data-flx="user.messaging-paused-help-modal.open.messaging-paused-help-modal" />
		)),
	);
}
