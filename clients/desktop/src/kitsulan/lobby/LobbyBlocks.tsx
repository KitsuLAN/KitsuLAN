// SPDX-License-Identifier: AGPL-3.0-or-later
// Виды блоков лобби (Ш5.4в2, Р171): живые каналы и участники. Данные — хранилища Fluxer, которые
// наполняют `Synced` и события шлюза: ни одного запроса, каждый видит только свои каналы.

import Channels from '@app/features/channel/state/Channels';
import type {Channel} from '@app/features/channel/models/Channel';
import GuildCount from '@app/features/guild/state/GuildCount';
import {selectChannel} from '@app/features/navigation/commands/NavigationCommands';
import ReadStates from '@app/features/read_state/state/ReadStates';
import styles from '@app/kitsulan/lobby/LobbyBlocks.module.css';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import * as SnowflakeUtils from '@fluxer/snowflake/src/SnowflakeUtils';
import type {Block} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import type {ReactNode} from 'react';

/** Умолчание сервера (`page.v1.LiveChannelsBlock.limit`). */
const DEFAULT_LIVE = 5;

const LIVE_CHANNELS = msg({
	message: 'Live channels',
	comment: 'Heading of a community lobby block with the channels that had messages most recently.',
});
const QUIET = msg({
	message: 'Nothing has been written here yet.',
	comment: 'Live channels block of a community lobby when no channel has messages.',
});
const MEMBERS = msg({
	message: 'Members',
	comment: 'Heading of a community lobby block with the number of members.',
});
const TOTAL = msg({message: '{count, plural, one {# member} other {# members}}'});
const ONLINE = msg({
	message: '{count} online',
	comment: 'Number of community members online on a card of the instance home page.',
});

function freshness(channel: Channel): bigint {
	return channel.lastMessageId === null ? 0n : BigInt(channel.lastMessageId);
}

/** «5 минут назад» на языке интерфейса. */
function ago(locale: string, ms: number): string {
	const format = new Intl.RelativeTimeFormat(locale, {numeric: 'auto'});
	const minutes = Math.round((ms - Date.now()) / 60_000);
	if (Math.abs(minutes) < 60) return format.format(minutes, 'minute');
	const hours = Math.round(minutes / 60);
	if (Math.abs(hours) < 24) return format.format(hours, 'hour');
	return format.format(Math.round(hours / 24), 'day');
}

const LiveChannels = observer(({guildId, limit}: {guildId: string; limit: number}) => {
	const {i18n} = useLingui();
	const channels = Channels.getGuildChannels(guildId)
		.filter((channel) => channel.type === ChannelTypes.GUILD_TEXT && channel.lastMessageId !== null)
		.slice()
		.sort((a, b) => {
			const diff = freshness(b) - freshness(a);
			return diff > 0n ? 1 : diff < 0n ? -1 : 0;
		})
		.slice(0, limit || DEFAULT_LIVE);
	return (
		<div className={styles.live}>
			<h3 className={styles.heading}>{i18n._(LIVE_CHANNELS)}</h3>
			{channels.length === 0 && <p className={styles.quiet}>{i18n._(QUIET)}</p>}
			{channels.map((channel) => (
				<button
					key={channel.id}
					type="button"
					className={styles.channel}
					onClick={() => selectChannel(guildId, channel.id)}
				>
					<span className={styles.name}>#{channel.name}</span>
					{ReadStates.hasVisibleUnread(channel.id) && <span className={styles.unread} />}
					<span className={styles.when}>
						{ago(i18n.locale, SnowflakeUtils.extractTimestamp(channel.lastMessageId ?? channel.id))}
					</span>
				</button>
			))}
		</div>
	);
});

const Members = observer(({guildId}: {guildId: string}) => {
	const {i18n} = useLingui();
	const counts = GuildCount.getCounts(guildId);
	return (
		<div className={styles.members}>
			<h3 className={styles.heading}>{i18n._(MEMBERS)}</h3>
			<div className={styles.counts}>
				<span>{i18n._(TOTAL, {count: counts?.memberCount ?? 0})}</span>
				<span className={styles.online}>{i18n._(ONLINE, {count: counts?.onlineCount ?? 0})}</span>
			</div>
		</div>
	);
});

/** Виды лобби для общей сетки страницы; прочие — общие виды. */
export function lobbyKind(guildId: string): (block: Block) => ReactNode | undefined {
	return (block) => {
		switch (block.kind.case) {
			case 'liveChannels':
				return <LiveChannels guildId={guildId} limit={block.kind.value.limit} />;
			case 'members':
				return <Members guildId={guildId} />;
			default:
				return undefined;
		}
	};
}
