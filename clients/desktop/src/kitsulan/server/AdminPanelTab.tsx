// SPDX-License-Identifier: AGPL-3.0-or-later
// «Сервер → Панель администратора» (Р298): вход в панель на сервере (`/admin`) и беда на сервере —
// какие проверки ядра (часы, место на диске, бэкап) не в порядке. Подробности и действия — в панели.

import {Button} from '@app/features/ui/button/Button';
import {openExternalUrl} from '@app/features/ui/utils/NativeUtils';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import HomeStore from '@app/kitsulan/home/HomeStore';
import pageStyles from '@app/kitsulan/page/PageEditor.module.css';
import styles from '@app/kitsulan/server/AdminPanelTab.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

const TITLE = msg({message: 'Admin panel', comment: 'Heading of the server admin panel settings tab.'});
const INTRO = msg({
	message:
		'The admin panel opens in the browser: server state, settings, people and the audit log. Sign in with this account; if you use a code from an authenticator app, it is asked there too.',
	comment: 'Explanation at the top of the server admin panel settings tab.',
});
const OPEN = msg({message: 'Open admin panel', comment: 'Button: open the server admin panel in the browser.'});
const ALL_GOOD = msg({message: 'The server checks are fine.', comment: 'Server health: no problems found.'});
const PROBLEMS = msg({
	message: 'The server needs attention:',
	comment: 'Server health: a list of failing checks follows.',
});
const CLOCK = msg({message: 'Clock is off', comment: 'Server health problem: the server clock drifts.'});
const DISK = msg({message: 'Disk is almost full', comment: 'Server health problem: little free disk space.'});
const BACKUP = msg({
	message: 'Backup failed or is overdue',
	comment: 'Server health problem: the backup failed or has not run for too long.',
});

const FILES = msg({
	message: 'File storage is full or unreachable',
	comment: 'Server health problem: the file storage node is almost full, does not respond, or file cleanup is stuck.',
});

const PROBLEM_LABELS = {clock: CLOCK, disk: DISK, backup: BACKUP, files: FILES} as const;

/** Подпись точки у «Панель администратора» и у кнопки настроек: на сервере беда (Р298). */
export const SERVER_ATTENTION_DESCRIPTOR = msg({
	message: 'The server needs attention',
	comment:
		'Screen reader text for the red dot on the admin panel settings item and the settings button when a server check fails.',
});

const AdminPanelTab = observer(() => {
	const {i18n} = useLingui();
	const problems = HomeStore.serverProblems;
	const open = () => void openExternalUrl(new URL('/admin', RuntimeConfig.apiEndpoint).toString());

	return (
		<div className={pageStyles.editor} data-flx="kitsulan.server-admin-panel">
			<h2 className={styles.title}>{i18n._(TITLE)}</h2>
			<p className={pageStyles.hint}>{i18n._(INTRO)}</p>
			{problems.length === 0 ? (
				<p className={pageStyles.hint}>{i18n._(ALL_GOOD)}</p>
			) : (
				<div role="alert">
					<p className={pageStyles.hint}>{i18n._(PROBLEMS)}</p>
					<ul className={styles.problems}>
						{problems.map((problem) => (
							<li key={problem}>
								{problem in PROBLEM_LABELS
									? i18n._(PROBLEM_LABELS[problem as keyof typeof PROBLEM_LABELS])
									: problem}
							</li>
						))}
					</ul>
				</div>
			)}
			<div>
				<Button onClick={open} data-flx="kitsulan.server-admin-panel.open">
					{i18n._(OPEN)}
				</Button>
			</div>
		</div>
	);
});

export default AdminPanelTab;
