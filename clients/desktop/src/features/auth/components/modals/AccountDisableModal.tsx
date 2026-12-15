// SPDX-License-Identifier: AGPL-3.0-or-later
import * as Modal from '@app/features/app/components/dialogs/Modal';
import {DISABLE_ACCOUNT_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {SelfService} from '@app/kitsulan/auth/SelfService';
import {useLingui} from '@lingui/react/macro';

export function AccountDisableModal() {
	const {i18n} = useLingui();
	return (
		<Modal.Root size="small" centered>
			<Modal.Header title={i18n._(DISABLE_ACCOUNT_DESCRIPTOR)} />
			<Modal.Content>
				<SelfService disable onDone={() => ModalCommands.pop()} />
			</Modal.Content>
		</Modal.Root>
	);
}
