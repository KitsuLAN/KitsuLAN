// SPDX-License-Identifier: AGPL-3.0-or-later
// Связь окна с оболочкой (Ш5.3д): что окно сообщает — кто вошёл и на каком инстансе (значок колонки,
// перезапуск), упоминания и непрочитанное (как у значка приложения Fluxer); что выполняет —
// «открой главную» по повторному щелчку по значку; что узнаёт — видно ли окно (Ш5.4б) и места
// колонки для списка инстансов под домиком (Р167). Вкладки (Ш5.4г, Р180): окно сообщает свой адрес,
// переходит на адрес выбранной вкладки и подписывает вкладки своего аккаунта; держит чаты рядом и чат в
// отдельном окне (`FrameChats`), переносит наборы вкладок через аккаунт (`FrameTabSets`).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {resolveInstanceBrandIconUrl} from '@app/features/auth/InstanceBranding';
import GuildReadState from '@app/features/guild/state/GuildReadState';
import Navigation from '@app/features/navigation/state/Navigation';
import SessionManager from '@app/features/platform/state/AuthSession';
import Users from '@app/features/user/state/Users';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import {HOME_PATH} from '@app/kitsulan/home/HomeRoutes';
import {inShellFrame, onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {FrameToShell} from '@app/kitsulan/shell/FrameProtocol';
import FrameChats from '@app/kitsulan/shell/FrameChats';
import FrameShellSlots from '@app/kitsulan/shell/FrameShellSlots';
import {storeAccountTabSets, watchAccountTabSets} from '@app/kitsulan/shell/FrameTabSets';
import {forwardTabKeys, watchTabPaths} from '@app/kitsulan/shell/FrameTabs';
import FrameVisibility from '@app/kitsulan/shell/FrameVisibility';
import {frameShortcutsApi} from '@app/kitsulan/shell/FrameShortcuts';
import {resolveVoiceConnectionProjection} from '@app/features/platform/utils/DesktopTrayBridge';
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
		// Значок инстанса (Р291) — гостевой адрес из описания инстанса; нет — буквы имени.
		iconUrl: resolveInstanceBrandIconUrl(snapshot),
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

type Route = Extract<FrameToShell, {type: 'route'}>;

/**
 * Адрес окна — для его вкладки; вне приложения (вход, регистрация) адреса нет. С запросом: иначе
 * вкладка теряет его, и оболочка уводит окно, открытое по ссылке с запросом, на адрес без него
 * (подтверждение входа `/login?handoff=1&code=…`, Ш5.5).
 */
function route(): Route | null {
	const location = Navigation.currentLocation;
	const path = location === null ? '' : `${location.pathname}${location.search}`;
	return SessionManager.currentAccountKey === null || path === '' ? null : {type: 'route', path};
}

/** Начать сообщать оболочке; возвращает остановку. Вне окна оболочки ничего не делает. */
export function startFrameReporter(): () => void {
	if (!inShellFrame()) return () => {};
	const stops: Array<() => void> = [identity, counters, route].map((read) =>
		reaction(
			read,
			(current: FrameToShell | null) => {
				if (current !== null) postToShell(current);
			},
			{fireImmediately: true, equals: compareStructural},
		),
	);
	stops.push(forwardTabKeys());
	// Оболочка Tauri отдаёт PTT окну, где голос подключён последним (Ш7в, Р273).
	if (frameShortcutsApi !== null) {
		stops.push(
			reaction(
				() => resolveVoiceConnectionProjection().connected,
				(connected) => postToShell({type: 'voice', connected}),
				{fireImmediately: true},
			),
		);
	}
	stops.push(watchAccountTabSets());
	// Щелчок в окне панели сплита — фокус ей (Р181).
	const onFocus = () => postToShell({type: 'focused'});
	window.addEventListener('focus', onFocus);
	stops.push(() => window.removeEventListener('focus', onFocus));
	let stopWatching = () => {};
	const stopCommands = onShellMessage((message) => {
		switch (message.type) {
			case 'open-home':
				RouterUtils.transitionTo(HOME_PATH);
				return;
			case 'navigate':
				RouterUtils.transitionTo(message.path);
				return;
			case 'watch-paths':
				stopWatching();
				stopWatching = watchTabPaths(message.paths);
				return;
			case 'visibility':
				FrameVisibility.set(message.visible);
				return;
			case 'slots':
				FrameShellSlots.apply(message);
				return;
			case 'chats':
				FrameChats.apply(message.panes);
				return;
			case 'popout':
				FrameChats.applyPopout(message.path);
				return;
			case 'popout-raise':
				FrameChats.raisePopout();
				return;
			case 'store-tab-sets':
				storeAccountTabSets(message.json);
				return;
		}
	});
	// Подписались — спросить, видно ли окно: сообщение о смене выбранного могло прийти раньше.
	postToShell({type: 'ready'});
	return () => {
		for (const stop of stops) stop();
		stopWatching();
		stopCommands();
	};
}
