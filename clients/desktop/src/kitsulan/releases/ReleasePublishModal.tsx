// SPDX-License-Identifier: AGPL-3.0-or-later
// Окно «Новая версия релиза» (Р307): название (новая версия — то же название), версия, заметки и
// файлы — по одному или папкой (пути внутри папки сохраняются). Публикует `publishRelease`.

import * as Modal from '@app/features/app/components/dialogs/Modal';
import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Input, Textarea} from '@app/features/ui/components/form/FormInput';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import {KitsunebiRefused} from '@app/kitsulan/files/KitsunebiUpload';
import {publishRelease, type ReleaseFileInput, releasePaths} from '@app/kitsulan/releases/ReleasePublish';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {FilePlusIcon, FolderPlusIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useRef, useState} from 'react';
import {connectErrorDetails} from '@app/kitsulan/ErrorTexts';

const MODAL_KEY = 'kitsulan-release-publish';
let publishedToastId: string | null = null;
const CONNECTION_FAILED = msg({message: 'Check your connection and try again.'});
const TITLE = msg({message: 'New release version', comment: 'Title of the window that publishes a release version (KitsuLAN).'});
const DESCRIPTION = msg({
	message: 'Anyone with the link can download these files, even without an account and while the server core is down.',
	comment: 'Explanation in the window that publishes a release version (KitsuLAN): release files are public.',
});
const NAME = msg({message: 'Release name', comment: 'Field label (KitsuLAN): name of the release; a new version keeps the same name.'});
const NAME_HINT = msg({
	message: 'A new version of an existing release uses the same name.',
	comment: 'Hint under the release name field (KitsuLAN).',
});
const VERSION = msg({message: 'Version', comment: 'Field label (KitsuLAN): version of the release, e.g. 1.2.'});
const NOTES = msg({message: 'What changed', comment: 'Field label (KitsuLAN): release notes.'});
const ADD_FILES = msg({message: 'Add files', comment: 'Button (KitsuLAN): pick files for a release version.'});
const ADD_FOLDER = msg({message: 'Add a folder', comment: 'Button (KitsuLAN): pick a whole folder; paths inside it are kept.'});
const FILES_SUMMARY = msg({
	message: '{count, plural, one {# file} other {# files}}, {size}',
	comment: 'Summary of the picked release files (KitsuLAN): how many and their total size.',
});
const EMPTY_FILES = msg({
	message: 'Empty files cannot be published: {names}',
	comment: 'Error (KitsuLAN): some picked release files are empty. {names} lists their paths.',
});
const PUBLISH = msg({message: 'Publish', comment: 'Button (KitsuLAN): publish the release version.'});
const PUBLISHING = msg({message: 'Publishing…', comment: 'Button (KitsuLAN) while a release version is being uploaded.'});
const CANCEL = msg({message: 'Cancel', comment: 'Button (KitsuLAN): close the release window.'});
const PUBLISHED = msg({message: 'Version published', comment: 'Toast (KitsuLAN): a release version was published.'});

interface Props {
	readonly channelId: string;
	readonly name?: string;
}

const ReleasePublishModal = observer(({channelId, name: initialName = ''}: Props) => {
	const {i18n} = useLingui();
	const locale = getFormattingLocale();
	const [name, setName] = useState(initialName);
	const [version, setVersion] = useState('');
	const [notes, setNotes] = useState('');
	const [files, setFiles] = useState<Array<ReleaseFileInput>>([]);
	const [progress, setProgress] = useState<number | null>(null);
	const [error, setError] = useState<string | null>(null);
	const abort = useRef<AbortController | null>(null);
	const filesInput = useRef<HTMLInputElement>(null);
	const folderInput = useRef<HTMLInputElement>(null);

	const add = (list: FileList | null) => {
		if (list === null) return;
		const picked = releasePaths(Array.from(list));
		setFiles((current) => {
			const byPath = new Map(current.map((entry) => [entry.path, entry]));
			for (const entry of picked) byPath.set(entry.path, entry);
			return [...byPath.values()];
		});
		setError(null);
	};

	const close = () => {
		abort.current?.abort();
		ModalCommands.popWithKey(MODAL_KEY);
	};

	const total = files.reduce((sum, {file}) => sum + file.size, 0);
	const busy = progress !== null;

	const publish = async () => {
		const empty = files.filter(({file}) => file.size === 0).map(({path}) => path);
		if (empty.length > 0) {
			setError(i18n._(EMPTY_FILES, {names: empty.join(', ')}));
			return;
		}
		abort.current = new AbortController();
		setProgress(0);
		setError(null);
		try {
			await publishRelease(
				{channelId: BigInt(channelId), name: name.trim(), version: version.trim(), notes, files},
				(done, all) => setProgress(all === 0 ? 1 : done / all),
				abort.current.signal,
			);
			ModalCommands.popWithKey(MODAL_KEY);
			publishedToastId = ToastCommands.success(i18n._(PUBLISHED));
		} catch (cause) {
			if (abort.current?.signal.aborted) return;
			setError(cause instanceof KitsunebiRefused && cause.status === 0 ? i18n._(CONNECTION_FAILED) : connectErrorDetails(cause));
			setProgress(null);
		}
	};

	return (
		<Modal.Root size="medium" centered onClose={close}>
			<Modal.Header title={i18n._(TITLE)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
					<div className={styles.fields}>
						<Input
							label={i18n._(NAME)}
							value={name}
							onChange={(event) => setName(event.target.value)}
							footer={i18n._(NAME_HINT)}
							maxLength={64}
							disabled={busy || initialName !== ''}
						/>
						<Input
							label={i18n._(VERSION)}
							value={version}
							onChange={(event) => setVersion(event.target.value)}
							maxLength={64}
							disabled={busy}
						/>
						<Textarea
							label={i18n._(NOTES)}
							value={notes}
							onChange={(event) => setNotes(event.target.value)}
							rows={4}
							disabled={busy}
						/>
						<div className={styles.pickers}>
							<Button
								variant="secondary"
								small
								leftIcon={<FilePlusIcon />}
								onClick={() => filesInput.current?.click()}
								disabled={busy}
							>
								{i18n._(ADD_FILES)}
							</Button>
							<Button
								variant="secondary"
								small
								leftIcon={<FolderPlusIcon />}
								onClick={() => folderInput.current?.click()}
								disabled={busy}
							>
								{i18n._(ADD_FOLDER)}
							</Button>
							<input
								ref={filesInput}
								className={styles.hidden}
								type="file"
								multiple
								onChange={(event) => add(event.target.files)}
							/>
							<input
								ref={(element) => {
									folderInput.current = element;
									element?.setAttribute('webkitdirectory', '');
								}}
								className={styles.hidden}
								type="file"
								multiple
								onChange={(event) => add(event.target.files)}
							/>
						</div>
						{files.length > 0 && (
							<>
								<div className={styles.summary}>
									{i18n._(FILES_SUMMARY, {count: files.length, size: formatFileSize(locale, total)})}
								</div>
								<ul className={styles.fileList}>
									{files.map(({path, file}) => (
										<li key={path} className={styles.fileRow}>
											<span className={styles.filePath} title={path}>
												{path}
											</span>
											<span className={styles.fileSize}>{formatFileSize(locale, file.size)}</span>
										</li>
									))}
								</ul>
							</>
						)}
						{progress !== null && (
							<div className={styles.progress} role="progressbar" aria-valuenow={Math.round(progress * 100)}>
								<div className={styles.progressBar} style={{width: `${Math.round(progress * 100)}%`}} />
							</div>
						)}
						{error !== null && <div className={styles.error}>{error}</div>}
					</div>
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={close}>
					{i18n._(CANCEL)}
				</Button>
				<Button
					onClick={publish}
					disabled={busy || name.trim() === '' || version.trim() === '' || files.length === 0}
				>
					{i18n._(busy ? PUBLISHING : PUBLISH)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
});

/** Окно публикации; `name` — новая версия уже опубликованного релиза. */
export function openReleasePublishModal(channelId: string, name?: string): void {
	if (publishedToastId !== null) {
		ToastCommands.destroyToast(publishedToastId);
		publishedToastId = null;
	}
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <ReleasePublishModal channelId={channelId} name={name} />),
		MODAL_KEY,
	);
}
