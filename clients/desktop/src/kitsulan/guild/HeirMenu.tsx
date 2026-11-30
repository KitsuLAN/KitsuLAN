// SPDX-License-Identifier: AGPL-3.0-or-later
// Наследник сообщества (Р288) видит своё место в очереди и может отказаться — пункт меню сообщества:
// выпадающего у шапки (компьютер; пункт рисует сама шапка) и листа действий (телефон). Не наследник —
// пункта нет.

import Authentication from '@app/features/auth/state/Authentication';
import type {MenuItemType} from '@app/features/ui/menu_bottom_sheet/MenuBottomSheet';
import GuildHeirs from '@app/kitsulan/guild/GuildHeirs';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {CrownSimpleIcon} from '@phosphor-icons/react';

const DECLINE = msg({
	message: 'Decline being heir #{position}',
	comment: 'Community menu item for an heir of the community: stop being an heir.',
});

/** Место текущего человека в очереди наследников с 1; не наследник — 0. */
export const heirPosition = (guildId: string): number =>
	GuildHeirs.position(guildId, Authentication.currentUserId);

export const declineHeirLabel = (i18n: I18n, position: number): string => i18n._(DECLINE, {position});

export const declineHeir = (guildId: string): void => void GuildHeirs.decline(guildId).catch(() => {});

/** Пункт листа действий сообщества; не наследник — `null`. Вызывать из отрисовки наблюдателя MobX. */
export function heirMenuItem(guildId: string, i18n: I18n): MenuItemType | null {
	const position = heirPosition(guildId);
	if (position === 0) return null;
	return {
		icon: <CrownSimpleIcon size={20} />,
		label: declineHeirLabel(i18n, position),
		onClick: () => declineHeir(guildId),
	};
}
