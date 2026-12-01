// SPDX-License-Identifier: AGPL-3.0-or-later
// Окно «Зеркала» канала «Релизы» (Р307, В3): адреса узлов Kitsunebi, которые держат копию публичного
// сообщества. Узел сервера — всегда первый источник; список подписывает ядро.

import * as Modal from '@app/features/app/components/dialogs/Modal';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Textarea} from '@app/features/ui/components/form/FormInput';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {releaseApi, setReleaseSources} from '@app/kitsulan/releases/ReleasePublish';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useState} from 'react';

const MODAL_KEY = 'kitsulan-release-mirrors';
const TITLE = msg({message: 'Mirrors', comment: 'Title of the window with mirrors of a community’s releases (KitsuLAN).'});
const DESCRIPTION = msg({
	message: 'Mirrors are Kitsunebi nodes that keep a copy of this community’s releases. If the server’s node is down, the app and the release page take files from them. Each file is checked by its address, so a mirror cannot swap it.',
	comment: 'Explanation in the mirrors window (KitsuLAN).',
});
const SERVER = msg({message: 'This server’s node: {address}', comment: 'Mirrors window (KitsuLAN): the server’s own node, always the first source.'});
const LIST = msg({message: 'Mirror addresses, one per line', comment: 'Field label in the mirrors window (KitsuLAN).'});
const HINT = msg({
	message: 'For example https://mirror.example. The mirror’s administrator follows this server: KITSUNEBI_FOLLOW.',
	comment: 'Hint under the mirror list (KitsuLAN): an address example and what the mirror admin sets.',
});
const SAVE = msg({message: 'Save', comment: 'Button in the mirrors window (KitsuLAN).'});
const CANCEL = msg({message: 'Cancel', comment: 'Button in the mirrors window (KitsuLAN).'});
const SAVED = msg({message: 'Mirrors saved', comment: 'Toast (KitsuLAN): the mirror list was saved and signed.'});

const ReleaseMirrorsModal = observer(({channelId}: {channelId: string}) => {
	const {i18n} = useLingui();
	const [instance, setInstance] = useState('');
	const [text, setText] = useState('');
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState<string | null>(null);

	useEffect(() => {
		releaseApi()
			.release.getReleaseSources({channelId: BigInt(channelId)})
			.then(({instance, mirrors}) => {
				setInstance(instance);
				setText(mirrors.join('\n'));
			})
			.catch((cause) => setError(kitsulanError(cause)?.message ?? String(cause)))
			.finally(() => setBusy(false));
	}, [channelId]);

	const close = () => ModalCommands.popWithKey(MODAL_KEY);

	const save = async () => {
		setBusy(true);
		setError(null);
		try {
			const mirrors = text
				.split('\n')
				.map((line) => line.trim())
				.filter((line) => line !== '');
			await setReleaseSources(channelId, mirrors);
			close();
			ToastCommands.success(i18n._(SAVED));
		} catch (cause) {
			const detail = kitsulanError(cause);
			const violations = detail?.fieldViolations.map((v) => v.description).join('; ');
			setError(violations || detail?.message || String(cause));
			setBusy(false);
		}
	};

	return (
		<Modal.Root size="medium" centered onClose={close}>
			<Modal.Header title={i18n._(TITLE)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
					<div className={styles.fields}>
						{instance !== '' && <div className={styles.summary}>{i18n._(SERVER, {address: instance})}</div>}
						<Textarea
							label={i18n._(LIST)}
							value={text}
							onChange={(event) => setText(event.target.value)}
							footer={i18n._(HINT)}
							rows={5}
							spellCheck={false}
							disabled={busy}
						/>
						{error !== null && <div className={styles.error}>{error}</div>}
					</div>
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={close}>
					{i18n._(CANCEL)}
				</Button>
				<Button onClick={save} disabled={busy}>
					{i18n._(SAVE)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
});

export function openReleaseMirrorsModal(channelId: string): void {
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <ReleaseMirrorsModal channelId={channelId} />),
		MODAL_KEY,
	);
}
