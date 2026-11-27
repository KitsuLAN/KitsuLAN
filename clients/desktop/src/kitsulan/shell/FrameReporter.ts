// SPDX-License-Identifier: AGPL-3.0-or-later
// Что окно сообщает оболочке (Ш5.3д): кто вошёл и на каком инстансе — для значка колонки и для
// перезапуска; упоминания и непрочитанное — те же, что Fluxer считает для значка приложения.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import GuildReadState from '@app/features/guild/state/GuildReadState';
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

type Counters = Extract<FrameToShell, {type: 'counters'}>;

function counters(): Counters {
	if (SessionManager.currentAccountKey === null) return {type: 'counters', mentions: 0, unread: false};
	return {
		type: 'counters',
		mentions: GuildReadState.mentionCountAcrossGuilds(RuntimeConfig.directMessagesDisabled),
		unread: GuildReadState.anyGuildUnread,
	};
}

/** Начать сообщать оболочке; возвращает остановку. Вне окна оболочки ничего не делает. */
export function startFrameReporter(): () => void {
	if (!inShellFrame()) return () => {};
	const stops = [identity, counters].map((read) =>
		reaction(
			read,
			(current: FrameToShell | null) => {
				if (current !== null) postToShell(current);
			},
			{fireImmediately: true, equals: compareStructural},
		),
	);
	return () => {
		for (const stop of stops) stop();
	};
}
