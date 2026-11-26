// SPDX-License-Identifier: AGPL-3.0-or-later

import * as Modal from '@app/features/app/components/dialogs/Modal';
import styles from '@app/features/auth/components/modals/RecoveryKitModal.module.css';
import {downloadBlob} from '@app/features/platform/utils/DownloadFile';
import {Button} from '@app/features/ui/button/Button';
import {Checkbox} from '@app/features/ui/checkbox/Checkbox';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import * as TextCopyCommands from '@app/features/ui/commands/TextCopyCommands';
import own from '@app/kitsulan/auth/RecoveryCodesModal.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {ClipboardIcon, DownloadIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';

/**
 * Коды восстановления сразу после регистрации (Р12): ядро выдаёт их в ответе `Register` один раз.
 * Заменяет «набор восстановления» Fluxer — у него один ключ, который клиент просит отдельным
 * запросом по паролю.
 */

const MODAL_KEY = 'kitsulan-recovery-codes';
const TITLE = msg`Your recovery codes`;
const DESCRIPTION = msg`Each code lets you back in once if you forget the password. They are shown only now. You can make new ones later in settings.`;
const WARNING = msg`Anyone with these codes can take over your account. Keep them where only you can reach them.`;
const COPY = msg`Copy`;
const DOWNLOAD = msg`Download as text`;
const ACKNOWLEDGE = msg`I've stored my recovery codes somewhere safe`;
const DONE = msg`Done`;

interface RecoveryCodesModalProps {
	codes: ReadonlyArray<string>;
	username?: string;
	onDone?: () => void;
}

const RecoveryCodesModal = observer(({codes, username, onDone}: RecoveryCodesModalProps) => {
	const {i18n} = useLingui();
	const [acknowledged, setAcknowledged] = useState(false);
	const text = codes.join('\n');
	const done = () => {
		if (!acknowledged) return;
		ModalCommands.popWithKey(MODAL_KEY);
		onDone?.();
	};
	const download = () => {
		const header = username ? `KitsuLAN — ${username}\n${window.location.host}\n\n` : '';
		downloadBlob(new Blob([header + text + '\n'], {type: 'text/plain'}), `kitsulan-recovery-codes${username ? `-${username}` : ''}.txt`);
	};
	return (
		<Modal.Root size="small" centered onClose={done}>
			<Modal.Header title={i18n._(TITLE)} hideCloseButton />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
					<div className={clsx(styles.keyGrid, own.codes)} role="group" aria-label={i18n._(TITLE)}>
						{codes.map((code) => (
							<span key={code} className={clsx(styles.keyGroup, own.code)}>
								{code}
							</span>
						))}
					</div>
					<p className={styles.warning}>{i18n._(WARNING)}</p>
					<div className={styles.buttonRow}>
						<Button small leftIcon={<DownloadIcon className={styles.buttonIcon} />} onClick={download}>
							{i18n._(DOWNLOAD)}
						</Button>
						<Button
							variant="secondary"
							small
							leftIcon={<ClipboardIcon className={styles.buttonIcon} />}
							onClick={() => TextCopyCommands.copy(i18n, text)}
						>
							{i18n._(COPY)}
						</Button>
					</div>
					<div className={styles.options}>
						<Checkbox checked={acknowledged} onChange={setAcknowledged}>
							<span className={styles.optionLabel}>{i18n._(ACKNOWLEDGE)}</span>
						</Checkbox>
					</div>
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button disabled={!acknowledged} onClick={done}>
					{i18n._(DONE)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
});

export function openRecoveryCodesModal(props: RecoveryCodesModalProps): void {
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <RecoveryCodesModal {...props} />),
		MODAL_KEY,
	);
}
