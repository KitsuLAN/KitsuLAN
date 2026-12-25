// SPDX-License-Identifier: AGPL-3.0-or-later
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {modal, push} from '@app/features/ui/commands/ModalCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {RadioGroup} from '@app/features/ui/radio_group/RadioGroup';
import {type Mode, participation} from './Participation';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useState} from 'react';

const TITLE = msg`Use your personal torrent pass?`;
const BODY = msg`Other peers and trackers can see your IP address. This personal pass is only for this torrent. It stays valid until revoked unless the server sets an expiry date. Do not share the exported file or link.`;
const EXTERNAL = msg`External torrents and magnet links can also contact the original trackers and web seeds. Those services may see your IP address even after your community pass is revoked.`;
const CONTINUE = msg`Continue with personal pass`;
const CHOOSE = msg`How do you want to download this file?`;
const SERVER = msg`Download via server`;
const PRIVATE = msg`The server sees your IP address. Your device does not join the swarm or upload to peers. No torrent pass is issued.`;
const DIRECT = msg`Share via torrent`;
const STOP = msg`Opening the file or link in a torrent client can start uploading. To stop sharing, stop the torrent in that client. Revoking the pass does not close existing connections.`;
const MIRROR = msg`Hosting a Kitsunebi mirror?`;
const PUBLIC = msg`A host can mirror public releases with KITSUNEBI_FOLLOW. The source and downloaders see the mirror’s address. This does not mirror private attachments or use your personal pass.`;
const CHANGED = msg`Your session changed. Open the download again.`;

function DownloadChoice({i18n, choice}: {i18n: I18n; choice: ReturnType<typeof participation>}) {
	const [mode, setMode] = useState<Mode>(choice.initial);
	const {hasServer} = choice;
	const direct = mode === 'direct';
	return (
		<ConfirmModal
			title={i18n._(hasServer ? CHOOSE : TITLE)}
			description={
				<div style={{display: 'grid', gap: 12}}>
					{hasServer && (
						<RadioGroup<Mode>
							aria-label={i18n._(CHOOSE)}
							value={mode}
							onChange={setMode}
							options={[
								{value: 'server', name: i18n._(SERVER), desc: i18n._(PRIVATE)},
								{value: 'direct', name: i18n._(DIRECT), desc: i18n._(BODY)},
							]}
						/>
					)}
					{!hasServer && <p>{i18n._(BODY)}</p>}
					{!hasServer && <p>{i18n._(EXTERNAL)}</p>}
					{direct && <p>{i18n._(STOP)}</p>}
					{hasServer && (
						<details>
							<summary style={{cursor: 'pointer'}}>{i18n._(MIRROR)}</summary>
							<p>{i18n._(PUBLIC)}</p>
						</details>
					)}
				</div>
			}
			primaryText={i18n._(direct ? CONTINUE : SERVER)}
			onPrimary={async () => {
				if (!(await choice.confirm(mode))) {
					ToastCommands.error(i18n._(CHANGED));
				}
			}}
		/>
	);
}

export function confirmPersonalTorrent(
	i18n: I18n,
	onDirect: (current: () => boolean) => Promise<void>,
	onServer?: () => void | Promise<void>,
): void {
	const choice = participation(
		() => ({token: SessionManager.token, endpoint: RuntimeConfig.apiEndpoint}),
		onDirect,
		onServer,
	);
	push(modal(() => <DownloadChoice i18n={i18n} choice={choice} />));
}
