// SPDX-License-Identifier: AGPL-3.0-or-later
// Что окно сообщает оболочке (Ш5.3д): кто вошёл и на каком инстансе — для значка колонки и для
// перезапуска. Счётчики — часть 2.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import Users from '@app/features/user/state/Users';
import {inShellFrame, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {FrameToShell} from '@app/kitsulan/shell/FrameProtocol';
import {compareStructural, reaction} from 'mobx';

type Identity = Extract<FrameToShell, {type: 'identity'}>;

function identity(): Identity | null {
	const accountKey = SessionManager.currentAccountKey;
	const user = Users.currentUser;
	const snapshot = RuntimeConfig.getSnapshotOrNull();
	if (accountKey === null || user === null || snapshot === null) return null;
	return {
		type: 'identity',
		accountKey,
		instanceUrl: RuntimeConfig.apiEndpoint,
		instanceName: RuntimeConfig.productName || new URL(RuntimeConfig.apiEndpoint).host,
		iconUrl: null,
		userName: user.globalName ?? user.username,
	};
}

/** Начать сообщать оболочке; возвращает остановку. Вне окна оболочки ничего не делает. */
export function startFrameReporter(): () => void {
	if (!inShellFrame()) return () => {};
	return reaction(
		identity,
		(current) => {
			if (current !== null) postToShell(current);
		},
		{fireImmediately: true, equals: compareStructural},
	);
}
