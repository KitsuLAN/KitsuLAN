// SPDX-License-Identifier: AGPL-3.0-or-later
// Значок наследника сообщества (Р288) рядом с именем в списке участников — рядом с короной владельца,
// чтобы очередь видели все участники. Подсказка — место в очереди. Не наследник — ничего.

import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import styles from '@app/kitsulan/guild/HeirBadge.module.css';
import GuildHeirs from '@app/kitsulan/guild/GuildHeirs';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {CrownSimpleIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';

const HEIR = msg({
	message: 'Heir #{position}',
	comment: 'Tooltip of the community heir badge in the member list.',
});

/** `className` — та же обёртка, что у короны владельца в этом списке: значок встаёт в ряд. */
export const HeirBadge = observer(
	({guildId, userId, className}: {guildId: string | undefined; userId: string; className?: string}) => {
		const {i18n} = useLingui();
		const position = guildId === undefined ? 0 : GuildHeirs.position(guildId, userId);
		if (position === 0) return null;
		return (
			<div className={className} data-flx="kitsulan.guild.heir-badge">
				<Tooltip text={i18n._(HEIR, {position})}>
					<CrownSimpleIcon className={styles.icon} />
				</Tooltip>
			</div>
		);
	},
);
