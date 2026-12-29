// SPDX-License-Identifier: AGPL-3.0-or-later
import ReleaseDownloads, {nativeReleases} from '@app/kitsulan/downloads/ReleaseDownloads';
import styles from '@app/kitsulan/releases/Releases.module.css';
import {Trans} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

export const DownloadMode = observer(() => {
	if (!nativeReleases) return null;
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
				<Trans>Choose a previous copy. KitsuLAN will compare a patch with a full download and save a new file.</Trans>
			)}
			{ReleaseDownloads.mode !== 'standard' && (
				<div><Trans>Direct connection without a proxy. Use standard download for mirrors or files over 16 GiB.</Trans></div>
			)}
		</div>
	);
});
