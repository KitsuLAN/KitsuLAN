// SPDX-License-Identifier: AGPL-3.0-or-later
// Пункт «Открыть в новой вкладке» для меню канала и беседы (Ш5.4г, Р180): данными меню Fluxer, поэтому
// он один на контекстное меню и лист на телефоне; на телефоне и вне оболочки вкладок нет — пункта
// тоже.

import {OpenLinkIcon} from '@app/features/ui/action_menu/ContextMenuIcons';
import type {MenuGroupType} from '@app/features/ui/menu_bottom_sheet/MenuBottomSheet';
import {openInNewTab, tabsAvailable} from '@app/kitsulan/shell/FrameTabs';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {useMemo} from 'react';

const OPEN_IN_NEW_TAB_DESCRIPTOR = msg({message: 'Open in new tab'});

/** Группа с одним пунктом или `null`, если вкладок нет или адреса нет. */
export function useOpenInNewTabGroup(path: string | null, onClose: () => void): MenuGroupType | null {
	const {i18n} = useLingui();
	const available = tabsAvailable();
	return useMemo(() => {
		if (path === null || !available) return null;
		return {
			items: [
				{
					icon: <OpenLinkIcon size={20} data-flx="kitsulan.shell.open-in-new-tab.icon" />,
					label: i18n._(OPEN_IN_NEW_TAB_DESCRIPTOR),
					onClick: () => {
						onClose();
						openInNewTab(path);
					},
				},
			],
		};
	}, [path, available, onClose, i18n]);
}
