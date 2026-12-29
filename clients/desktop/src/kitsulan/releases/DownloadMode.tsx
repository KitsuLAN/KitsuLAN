// SPDX-License-Identifier: AGPL-3.0-or-later
import ReleaseDownloads, {nativeReleases} from '@app/kitsulan/downloads/ReleaseDownloads';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {Trans} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

export const DownloadMode = observer(() => {
	if (!nativeReleases) return null;
	const item = ReleaseDownloads.active;
	return (
		<div className={styles.summary}>
			<label className={styles.mode}>
				<Trans>Release downloads on this device</Trans>
				<select value={ReleaseDownloads.mode} onChange={(event) => ReleaseDownloads.select(event.target.value)}>
					<option value="standard"><Trans>Standard download</Trans></option>
					<option value="full"><Trans>Save full file</Trans></option>
					<option value="auto"><Trans>Update from an existing file</Trans></option>
				</select>
			</label>
			{ReleaseDownloads.mode === 'auto' && (
				<Trans>The server will receive the hash of the previous copy you choose. KitsuLAN will save a new file using a patch or a full download.</Trans>
			)}
			{ReleaseDownloads.mode !== 'standard' && (
				<div><Trans>Direct connection without a proxy. Use standard download for mirrors or files over 16 GiB.</Trans></div>
			)}
			{item && (
				<div role="status" className={styles.mode}>
					<span dir="auto">{item.name}</span>
					{item.cancelling ? (
						<Trans>Cancelling download…</Trans>
					) : item.done === item.size ? (
						<Trans>Verifying file…</Trans>
					) : (
						<progress value={item.done || undefined} max={item.size} aria-label={item.name} />
					)}
					<button type="button" className={styles.link} disabled={item.cancelling} onClick={ReleaseDownloads.cancel}>
						<Trans>Cancel download</Trans>
					</button>
				</div>
			)}
		</div>
	);
});
