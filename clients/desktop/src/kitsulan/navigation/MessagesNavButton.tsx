// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * Вкладка «Сообщения» нижней панели телефона: сразу открывает список личных
 * сообщений. Discord её убрал, и люди жалуются — у нас она есть. Счётчик —
 * сколько личных каналов с непрочитанным.
 */

import {Routes} from '@app/app/Routes';
import navStyles from '@app/features/app/components/layout/MobileBottomNav.module.css';
import Channels from '@app/features/channel/state/Channels';
import * as NavigationCommands from '@app/features/navigation/commands/NavigationCommands';
import {useLocation} from '@app/features/platform/components/router/RouterReact';
import ReadStates from '@app/features/read_state/state/ReadStates';
import {MentionBadge} from '@app/features/ui/components/MentionBadge';
import styles from '@app/kitsulan/navigation/MessagesNavButton.module.css';
import {Trans} from '@lingui/react/macro';
import {ChatCircleIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observer} from 'mobx-react-lite';

export const MessagesNavButton = observer(() => {
	const location = useLocation();
	const active = Routes.isDMRoute(location.pathname);
	// Перечитывается, когда меняется прочитанное личных каналов.
	void ReadStates.privateChannelVersion;
	const unread = Channels.dmChannels.filter((channel) => ReadStates.hasUnreadPrivateChannel(channel.id)).length;

	return (
		<button
			type="button"
			onClick={() => {
				if (location.pathname !== Routes.ME) NavigationCommands.deselectGuild();
			}}
			className={clsx(navStyles.navButton, active ? navStyles.navButtonActive : navStyles.navButtonInactive)}
			aria-current={active ? 'page' : undefined}
			data-flx="kitsulan.mobile-bottom-nav.messages"
		>
			<span className={styles.iconWrap}>
				<ChatCircleIcon weight="fill" className={navStyles.icon} />
				{unread > 0 && (
					<span className={styles.badge}>
						<MentionBadge mentionCount={unread} size="small" />
					</span>
				)}
			</span>
			<span className={navStyles.label}>
				<Trans>Messages</Trans>
			</span>
		</button>
	);
});
