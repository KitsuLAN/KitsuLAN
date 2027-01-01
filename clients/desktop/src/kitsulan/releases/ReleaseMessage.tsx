// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщение-версия релиза (Р307): строка «опубликовал версию» и карточка — заметки, файлы из
// манифеста (узел отдаёт его без входа), скачивание, ссылка на страницу релиза, новая версия и снятие
// с публикации для тех, у кого есть право.

import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import type {Channel} from '@app/features/channel/models/Channel';
import {SystemMessage} from '@app/features/channel/components/SystemMessage';
import {SystemMessageUsername} from '@app/features/channel/components/SystemMessageUsername';
import {useSystemMessageData} from '@app/features/messaging/hooks/useSystemMessageData';
import type {Message} from '@app/features/messaging/models/MessagingMessage';
import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import Permission from '@app/features/permissions/state/Permission';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import * as TextCopyCommands from '@app/features/ui/commands/TextCopyCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import ReleaseDownloads from '@app/kitsulan/downloads/ReleaseDownloads';
import {DownloadMode} from '@app/kitsulan/releases/DownloadMode';
import Downloads from '@app/kitsulan/downloads/Downloads';
import {DOWNLOAD_FAILED, DOWNLOAD_STARTED} from '@app/kitsulan/downloads/LargeDownload';
import {downloadBlob} from '@app/features/platform/utils/DownloadFile';
import {MAX_RELEASE_BLOB, verifiedReleaseBlob} from '@app/kitsulan/releases/ReleaseFile';
import {blake3Hex} from '@app/kitsulan/files/Blake3';
import {currentFilesUrl, currentPublicFiles} from '@app/kitsulan/instance/InstanceFiles';
import {type ReleaseVersion, previousManifests, releaseOf} from '@app/kitsulan/releases/ReleaseMessages';
import {openReleasePublishModal} from '@app/kitsulan/releases/ReleasePublishModal';
import {releasePageUrl, releaseSources, withdrawRelease} from '@app/kitsulan/releases/ReleasePublish';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {msg} from '@lingui/core/macro';
import {Trans, useLingui} from '@lingui/react/macro';
import {PackageIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';
import {connectErrorText} from '@app/kitsulan/ErrorTexts';

const NATIVE_RESULTS = {
	full: msg`Full file saved`,
	patch: msg`Updated file saved using a patch`,
	exists: msg`Choose a new file name. Existing files are never replaced.`,
	stale: msg`The selected file is already current or changed during the download.`,
	integrity: msg`Verification failed. No file was saved.`,
	busy: msg`Cannot add this file to the download queue right now.`,
	failed: msg`Could not save this file. Try standard download.`,
};
const SUPERSEDED = msg({
	message: 'Replaced by a newer version',
	comment: 'Badge on a release version card (KitsuLAN): a newer version was published; this one is no longer kept pinned.',
});
const WITHDRAWN = msg({
	message: 'Withdrawn',
	comment: 'Badge on a release version card (KitsuLAN): the release was withdrawn and its files removed from the server.',
});
const SUMMARY = msg({
	message: '{count, plural, one {# file} other {# files}}, {size}',
	comment: 'Release card (KitsuLAN): how many files the version has and their total size.',
});
const SHOW_FILES = msg({message: 'Files', comment: 'Release card button (KitsuLAN): show the list of files of the version.'});
const HIDE_FILES = msg({message: 'Hide files', comment: 'Release card button (KitsuLAN): hide the list of files.'});
const DOWNLOAD = msg({message: 'Download', comment: 'Release card (KitsuLAN): download one file of the version.'});
const COPY_LINK = msg({
	message: 'Copy page link',
	comment: 'Release card button (KitsuLAN): copy the link to the public page of the release, readable without an account.',
});
const NEW_VERSION = msg({message: 'New version', comment: 'Release card button (KitsuLAN): publish a new version of this release.'});
const WITHDRAW = msg({message: 'Withdraw', comment: 'Release card button (KitsuLAN): withdraw the release from publication.'});
const WITHDRAW_TITLE = msg({message: 'Withdraw release {name}?', comment: 'Confirmation title (KitsuLAN).'});
const WITHDRAW_BODY = msg({
	message: 'The files of all its versions will be removed from the server and its page will say it was withdrawn. Copies other people or mirrors made stay with them.',
	comment: 'Confirmation text (KitsuLAN) before withdrawing a release.',
});
const MANIFEST_FAILED = msg({
	message: 'Could not load the list of files',
	comment: 'Release card (KitsuLAN): the manifest with the list of files could not be loaded.',
});

interface ManifestFile {
	readonly path: string;
	readonly blake3: string;
	readonly size: number;
}

const baseName = (path: string): string => path.split('/').pop() || path;

interface Loaded {
	readonly files: Array<ManifestFile>;
	/** Источник, ответивший первым: с него ссылки на файлы. */
	readonly base: string;
	/** Остальные источники — загрузчику вместе с первым (В3). */
	readonly others: Array<string>;
}

/**
 * Манифест версии — с первого ответившего источника (узел инстанса, затем зеркала, В3); байты
 * сверяются с адресом манифеста: зеркалу не верят на слово.
 */
async function loadManifest(release: ReleaseVersion): Promise<Loaded> {
	const sources = await releaseSources(release.channelId).catch(() => null);
	const instance = sources?.instance || currentFilesUrl();
	const bases = [...(instance ? [instance] : []), ...(sources?.mirrors ?? [])];
	for (const base of bases) {
		try {
			const response = await fetch(`${base}/v1/public/${release.manifest}`);
			if (!response.ok) continue;
			const bytes = await response.blob();
			if ((await blake3Hex(bytes)) !== release.manifest) continue;
			const manifest = JSON.parse(await bytes.text()) as {files?: Array<ManifestFile>};
			return {files: manifest.files ?? [], base, others: bases.filter((other) => other !== base)};
		} catch {
			// Следующий источник.
		}
	}
	throw new Error('ни один источник не отдал манифест');
}

const ReleaseCard = observer(({release, channel}: {release: ReleaseVersion; channel: Channel}) => {
	const {i18n} = useLingui();
	const locale = getFormattingLocale();
	const [loaded, setLoaded] = useState<Loaded | null>(null);
	const [open, setOpen] = useState(false);
	const [failed, setFailed] = useState(false);
	const canPublish = Permission.can(Permissions.PUBLISH_FILES, channel);
	const live = !release.withdrawn;

	const toggle = () => {
		if (open) {
			setOpen(false);
			return;
		}
		setOpen(true);
		if (loaded !== null) return;
		setFailed(false);
		loadManifest(release)
			.then(setLoaded)
			.catch(() => setFailed(true));
	};

	const download = (file: ManifestFile, from: Loaded) => {
		if (ReleaseDownloads.mode !== 'standard') {
			void ReleaseDownloads.start({
				base: from.base, hash: file.blake3, size: file.size, name: baseName(file.path),
				ru: i18n.locale.startsWith('ru'),
				history: ReleaseDownloads.mode === 'auto' ? {
					release: release.name, path: file.path, manifests: previousManifests(release),
				} : undefined,
			}).then((result) => {
				if (result === 'cancelled') return;
				const notify = result === 'patch' || result === 'full' ? ToastCommands.success : ToastCommands.error;
				notify(i18n._(NATIVE_RESULTS[result]));
			});
			return;
		}
		if (!Downloads.canDownloadPublic(file.size)) {
			void verifiedReleaseBlob(from.base, file, blake3Hex)
				.then((blob) => downloadBlob(blob, baseName(file.path)))
				.catch(() => ToastCommands.error(i18n._(DOWNLOAD_FAILED)));
			return;
		}
		const mirrors = [from.base, ...from.others].filter((base) => base !== currentFilesUrl());
		Downloads.startPublic({hex: file.blake3, size: file.size, name: baseName(file.path), mirrors})
			.then((outcome) => outcome === 'started' && ToastCommands.success(i18n._(DOWNLOAD_STARTED)))
			.catch(() => ToastCommands.error(i18n._(DOWNLOAD_FAILED)));
	};

	const withdraw = () =>
		ModalCommands.push(
			modal(() => (
				<ConfirmModal
					title={i18n._(WITHDRAW_TITLE, {name: release.name})}
					description={i18n._(WITHDRAW_BODY)}
					primaryText={i18n._(WITHDRAW)}
					primaryVariant="danger"
					onPrimary={async () => {
						try {
							await withdrawRelease(BigInt(release.channelId), release.name);
						} catch (cause) {
							ToastCommands.error(connectErrorText(cause));
						}
					}}
				/>
			)),
		);

	return (
		<div className={styles.card}>
			<div className={styles.cardHeader}>
				<span className={styles.cardName}>{release.name}</span>
				<span className={styles.cardVersion}>{release.version}</span>
				{release.withdrawn && <span className={styles.badge}>{i18n._(WITHDRAWN)}</span>}
				{!release.withdrawn && release.superseded && <span className={styles.badge}>{i18n._(SUPERSEDED)}</span>}
			</div>
			{release.notes !== '' && <div className={styles.notes}>{release.notes}</div>}
			<div className={styles.summary}>
				{i18n._(SUMMARY, {count: release.fileCount, size: formatFileSize(locale, release.sizeBytes)})}
			</div>
			{live && (
				<div className={styles.actions}>
					<Button variant="secondary" small onClick={toggle}>
						{i18n._(open ? HIDE_FILES : SHOW_FILES)}
					</Button>
					{!release.superseded && (
						<Button
							variant="secondary"
							small
							onClick={() => TextCopyCommands.copy(i18n, releasePageUrl(release.guildId, release.name))}
						>
							{i18n._(COPY_LINK)}
						</Button>
					)}
					{canPublish && currentPublicFiles() && !release.superseded && (
						<Button variant="secondary" small onClick={() => openReleasePublishModal(release.channelId, release.name)}>
							{i18n._(NEW_VERSION)}
						</Button>
					)}
					{canPublish && !release.superseded && (
						<Button variant="danger" small onClick={withdraw}>
							{i18n._(WITHDRAW)}
						</Button>
					)}
				</div>
			)}
			{live && open && failed && <div className={styles.error}>{i18n._(MANIFEST_FAILED)}</div>}
			{live && open && loaded !== null && (
				<>
					<DownloadMode />
					<ul className={styles.fileList}>
						{loaded.files.map((file) => (
							<li key={file.path} className={styles.fileRow}>
								<span className={styles.filePath} title={file.path}>
									{file.path}
								</span>
								<span className={styles.fileSize}>
									{formatFileSize(locale, file.size)}{' '}
									{ReleaseDownloads.mode !== 'standard' && (file.size <= 0 || file.size > 16 * 1024 ** 3) ? (
										<button type="button" className={styles.link} onClick={() => ReleaseDownloads.select('standard')}>
											<Trans>Use standard download</Trans>
										</button>
									) : ReleaseDownloads.mode !== 'standard' || file.size <= MAX_RELEASE_BLOB || Downloads.canDownloadPublic(file.size) ? (
										<button
											type="button"
											className={styles.link}
											disabled={ReleaseDownloads.mode !== 'standard' && ReleaseDownloads.has(loaded.base, file.blake3)}
											onClick={() => download(file, loaded)}
										>
											{i18n._(DOWNLOAD)}
										</button>
									) : (
										<a className={styles.link} target="_blank" rel="noopener noreferrer" href={`${loaded.base}/v1/public/${file.blake3}`} download={baseName(file.path)}>
											{i18n._(DOWNLOAD)}
										</a>
									)}
								</span>
							</li>
						))}
					</ul>
				</>
			)}
		</div>
	);
});

export const ReleaseMessage = observer(({message}: {message: Message}) => {
	const {author, channel, guild} = useSystemMessageData(message);
	const release = releaseOf(message.id);
	if (!channel || release === undefined) return null;
	const version = release.version;
	const name = release.name;
	const content = (
		<>
			<Trans>
				<SystemMessageUsername key={author.id} author={author} guild={guild} message={message} /> published
				version {version} of {name}.
			</Trans>
			<ReleaseCard release={release} channel={channel} />
		</>
	);
	return <SystemMessage icon={PackageIcon} iconWeight="bold" message={message} messageContent={content} />;
});
