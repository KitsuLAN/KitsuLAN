// SPDX-License-Identifier: AGPL-3.0-or-later
// Лобби сообщества (Ш5.4в2, Р168–Р172): страница из блоков по адресу `/channels/:guildId/lobby`,
// пункт «Лобби» — над деревом каналов. Ненастроенное лобби собирается здесь же: описание
// сообщества, живые каналы, участники — ничего не хранится (Р172).

import {Routes} from '@app/app/Routes';
import {ChannelHeader} from '@app/features/channel/components/ChannelHeader';
import {ChannelViewScaffold} from '@app/features/channel/components/channel_view/ChannelViewScaffold';
import Guilds from '@app/features/guild/state/Guilds';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import Permission from '@app/features/permissions/state/Permission';
import {remFromPx} from '@app/features/theme/layout/RemFromPx';
import {Button} from '@app/features/ui/button/Button';
import {Scroller} from '@app/features/ui/components/Scroller';
import {useFluxerDocumentTitle} from '@app/features/window/hooks/useFluxerDocumentTitle';
import styles from '@app/kitsulan/lobby/GuildLobby.module.css';
import {lobbyKind} from '@app/kitsulan/lobby/LobbyBlocks';
import {defaultLobby} from '@app/kitsulan/lobby/DefaultLobby';
import {LobbyEditor} from '@app/kitsulan/lobby/LobbyEditor';
import {LOBBY} from '@app/kitsulan/lobby/LobbyRoutes';
import LobbyStore from '@app/kitsulan/lobby/LobbyStore';
import {PageGrid} from '@app/kitsulan/page/PageGrid';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {DoorOpenIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useMemo, useState} from 'react';

const EDIT_LOBBY = msg({
	message: 'Edit lobby',
	comment: 'Button of a community manager on the community lobby page.',
});

export const GuildLobbyPage = observer(({guildId}: {guildId: string}) => {
	const {i18n} = useLingui();
	const [editing, setEditing] = useState(false);
	const guild = Guilds.getGuild(guildId);
	const canEdit = Permission.can(Permissions.MANAGE_GUILD, {guildId});
	useFluxerDocumentTitle(useMemo(() => [i18n._(LOBBY), guild?.name], [guild?.name, i18n.locale]));
	const lobby = LobbyStore.get(guildId);
	const blocks =
		lobby !== undefined && lobby.page.blocks.length > 0 ? lobby.page.blocks : defaultLobby(LobbyStore.description(guildId));
	const header = (
		<div className={styles.headerLeft}>
			<DoorOpenIcon className={styles.headerIcon} size={remFromPx(20)} />
			<span className={styles.headerLabel}>{i18n._(LOBBY)}</span>
		</div>
	);
	return (
		<ChannelViewScaffold
			header={
				<ChannelHeader
					leftContent={header}
					showMembersToggle={false}
					showPins={false}
					// «Назад» на телефоне — к списку каналов сообщества: у лобби нет канала, по которому шапка
					// нашла бы его сама.
					onBackClick={() => RouterUtils.transitionTo(Routes.guildChannel(guildId))}
				/>
			}
			chatArea={
				<Scroller className={styles.scroller} key={`kitsulan-lobby-${guildId}`}>
					<div className={styles.lobby}>
						<header className={styles.header}>
							<h1 className={styles.title}>{guild?.name}</h1>
							{canEdit && !editing && (
								<Button small variant="secondary" onClick={() => setEditing(true)}>
									{i18n._(EDIT_LOBBY)}
								</Button>
							)}
						</header>
						{editing ? (
							<LobbyEditor guildId={guildId} onClose={() => setEditing(false)} />
						) : (
							<PageGrid blocks={blocks} renderKind={lobbyKind(guildId)} />
						)}
					</div>
				</Scroller>
			}
		/>
	);
});
