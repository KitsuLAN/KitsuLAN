// SPDX-License-Identifier: AGPL-3.0-or-later
// Наборы вкладок в аккаунте (Ш5.4г, Р192): окно аккаунта хранит их в синхронизируемых настройках
// Fluxer (`SyncedPreferences.kitsulanTabSets`) — ядро держит этот блок целиком и не разбирает, так что
// контракт ядра не меняется. Окно сообщает оболочке, что лежит в аккаунте (и при изменении с другого
// устройства), и по её просьбе записывает новое. Сами наборы — дело оболочки.

import UserSettings from '@app/features/user/state/UserSettings';
import {postToShell} from '@app/kitsulan/shell/FrameLink';
import {reaction} from 'mobx';

/** Сообщать оболочке наборы аккаунта; возвращает остановку. */
export function watchAccountTabSets(): () => void {
	return reaction(
		() => (UserSettings.isHydrated() ? (UserSettings.getSubPreference('kitsulanTabSets') ?? null) : undefined),
		(json) => {
			if (json !== undefined) postToShell({type: 'account-tab-sets', json});
		},
		{fireImmediately: true},
	);
}

/** Записать наборы в аккаунт: настройки Fluxer отправят их ядру сами, как любую другую. */
export function storeAccountTabSets(json: string): void {
	void UserSettings.setSubPreference('kitsulanTabSets', json);
}
