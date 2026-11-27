// SPDX-License-Identifier: AGPL-3.0-or-later
// Связь окна с оболочкой (Ш5.3д): что окно сообщает — кто вошёл и на каком инстансе (значок колонки,
// перезапуск), упоминания и непрочитанное (как у значка приложения Fluxer); что выполняет —
// «открой главную» по повторному щелчку по значку; что узнаёт — видно ли окно (Ш5.4б) и места
// колонки для списка инстансов под домиком (Р167).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import GuildReadState from '@app/features/guild/state/GuildReadState';
import SessionManager from '@app/features/platform/state/AuthSession';
import Users from '@app/features/user/state/Users';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import {HOME_PATH} from '@app/kitsulan/home/HomeRoutes';
import {inShellFrame, onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {FrameToShell} from '@app/kitsulan/shell/FrameProtocol';
import FrameShellSlots from '@app/kitsulan/shell/FrameShellSlots';
import FrameVisibility from '@app/kitsulan/shell/FrameVisibility';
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
	const stopCommands = onShellMessage((message) => {
		switch (message.type) {
			case 'open-home':
				RouterUtils.transitionTo(HOME_PATH);
				return;
			case 'visibility':
				FrameVisibility.set(message.visible);
				return;
			case 'slots':
				FrameShellSlots.apply(message);
				return;
		}
	});
	// Подписались — спросить, видно ли окно: сообщение о смене выбранного могло прийти раньше.
	postToShell({type: 'ready'});
	return () => {
		for (const stop of stops) stop();
		stopCommands();
	};
}
