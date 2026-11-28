// SPDX-License-Identifier: AGPL-3.0-or-later
// Пункты оболочки в меню канала и беседы (Ш5.4г): «Открыть в новой вкладке» (Р180), «Открыть рядом»
// (Р184) и «В отдельное окно» (Р187). Данными меню Fluxer, поэтому группа одна на контекстное меню и
// лист на телефоне; на телефоне и вне оболочки вкладок нет — группы тоже.

import Navigation from '@app/features/navigation/state/Navigation';
import {remFromPx} from '@app/features/theme/layout/RemFromPx';
import {OpenLinkIcon, PopOutIcon} from '@app/features/ui/action_menu/ContextMenuIcons';
import type {MenuGroupType, MenuItemType} from '@app/features/ui/menu_bottom_sheet/MenuBottomSheet';
import {chatChannelId} from '@app/kitsulan/shell/FrameChats';
import {openBeside, openInNewTab, openInSeparateWindow, tabsAvailable} from '@app/kitsulan/shell/FrameTabs';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {ColumnsPlusRightIcon} from '@phosphor-icons/react';
import {useMemo} from 'react';

const OPEN_IN_NEW_TAB_DESCRIPTOR = msg({message: 'Open in new tab'});
const OPEN_BESIDE_DESCRIPTOR = msg({
	message: 'Open beside',
	comment: 'Context menu item of a channel or conversation: show it next to the current chat.',
});
const OPEN_IN_SEPARATE_WINDOW_DESCRIPTOR = msg({
	message: 'Open in a separate window',
	comment: 'Context menu item of a channel or conversation: move its chat into its own browser window.',
});

/** Группа пунктов оболочки или `null`, если вкладок нет или адреса нет. */
export function useShellTabGroup(path: string | null, onClose: () => void): MenuGroupType | null {
	const {i18n} = useLingui();
	const available = tabsAvailable();
	const routeChannelId = Navigation.channelId;
	return useMemo(() => {
		if (path === null || !available) return null;
		const run = (action: (path: string) => void) => () => {
			onClose();
			action(path);
		};
		const items: Array<MenuItemType> = [
			{
				icon: <OpenLinkIcon size={20} data-flx="kitsulan.shell.tab-menu.new-tab-icon" />,
				label: i18n._(OPEN_IN_NEW_TAB_DESCRIPTOR),
				onClick: run(openInNewTab),
			},
		];
		const channelId = chatChannelId(path);
		if (channelId !== null && channelId !== routeChannelId) {
			items.push({
				icon: <ColumnsPlusRightIcon size={remFromPx(20)} weight="regular" data-flx="kitsulan.shell.tab-menu.beside-icon" />,
				label: i18n._(OPEN_BESIDE_DESCRIPTOR),
				onClick: run(openBeside),
			});
		}
		if (channelId !== null) {
			items.push({
				icon: <PopOutIcon size={20} data-flx="kitsulan.shell.tab-menu.separate-window-icon" />,
				label: i18n._(OPEN_IN_SEPARATE_WINDOW_DESCRIPTOR),
				onClick: run(openInSeparateWindow),
			});
		}
		return {items};
	}, [path, available, routeChannelId, onClose, i18n]);
}
