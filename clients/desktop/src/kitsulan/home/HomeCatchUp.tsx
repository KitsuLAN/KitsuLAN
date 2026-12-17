// SPDX-License-Identifier: AGPL-3.0-or-later
// «Догнать» в личной части главной (Ш5.4в1, Р136): каналы сообществ с непрочитанным — с упоминаниями
// первыми — и последние личные беседы. Данные — хранилища Fluxer, которые наполняют `Synced` и события
// шлюза: ни одного запроса, список меняется на лету.

import Channels from '@app/features/channel/state/Channels';
import type {Channel} from '@app/features/channel/models/Channel';
import {getDMDisplayName} from '@app/features/channel/utils/ChannelUtils';
import Guilds from '@app/features/guild/state/Guilds';
import {selectChannel} from '@app/features/navigation/commands/NavigationCommands';
import ReadStates from '@app/features/read_state/state/ReadStates';
import UserGuildSettings from '@app/features/user/state/UserGuildSettings';
import styles from '@app/kitsulan/home/HomeCatchUp.module.css';
import {initials} from '@app/kitsulan/home/initials';
import {ME} from '@fluxer/constants/src/AppConstants';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

/** Сколько строк в каждом списке (Р136). */
const LIMIT = 5;

const CATCH_UP = msg({
	message: 'Catch up',
	comment: 'Heading of the instance home page section with unread channels and recent direct messages.',
});
const IN_COMMUNITIES = msg({
	message: 'Unread in communities',
	comment: 'Subheading of the catch-up section of the instance home page.',
});
const DIRECT = msg({
	message: 'Recent direct messages',
	comment: 'Subheading of the catch-up section of the instance home page.',
});
const MENTIONS = msg({
	message: '{count, plural, one {# mention} other {# mentions}}',
	comment: 'Badge of a channel in the catch-up section of the instance home page.',
});
const NEW = msg({
	message: '{count} new',
	comment: 'Number of unread messages of a channel in the catch-up section of the instance home page.',
});
const UNREAD = msg({
	message: 'New',
	comment: 'Badge of a channel with unread messages whose number is not known yet (catch-up on the instance home page).',
});

interface Row {
	readonly channel: Channel;
	readonly place: string;
	readonly mentions: number;
	/** Есть непрочитанное — Fluxer знает всегда, по последнему сообщению и отметке прочтения. */
	readonly fresh: boolean;
	/** Сколько — Fluxer знает, только если сообщения канала загружались; 0 — неизвестно. */
	readonly unread: number;
}

/** Свежее — больше: id сообщений — snowflake, строки разной длины сравниваются числом. */
function freshness(channel: Channel): bigint {
	return channel.lastMessageId === null ? 0n : BigInt(channel.lastMessageId);
}

function byFreshness(a: Row, b: Row): number {
	const diff = freshness(b.channel) - freshness(a.channel);
	return diff > 0n ? 1 : diff < 0n ? -1 : 0;
}

/** Текстовые каналы сообществ с непрочитанным; заглушённые — только с упоминаниями. */
function unreadInCommunities(): Array<Row> {
	const rows: Array<Row> = [];
	for (const guild of Guilds.getGuilds()) {
		for (const channel of Channels.getGuildChannels(guild.id)) {
			if (channel.type !== ChannelTypes.GUILD_TEXT) continue;
			const mentions = ReadStates.getVisibleMentionCount(channel.id);
			const fresh = ReadStates.hasVisibleUnread(channel.id);
			const muted =
				UserGuildSettings.isGuildOrChannelMuted(guild.id, channel.id) ||
				UserGuildSettings.isParentCategoryMuted(guild.id, channel.id);
			if (mentions === 0 && (!fresh || muted)) continue;
			rows.push({channel, place: guild.name, mentions, fresh, unread: ReadStates.getVisibleUnreadCount(channel.id)});
		}
	}
	return rows.sort((a, b) => b.mentions - a.mentions || byFreshness(a, b)).slice(0, LIMIT);
}

/** Беседы с людьми по свежести последнего сообщения; заметки себе — не беседа. */
function recentDirect(): Array<Row> {
	return Channels.getPrivateChannels()
		.filter((channel) => channel.type !== ChannelTypes.DM_PERSONAL_NOTES && channel.lastMessageId !== null)
		.map((channel) => ({
			channel,
			place: getDMDisplayName(channel),
			mentions: ReadStates.getPrivateChannelMentionCount(channel.id),
			fresh: ReadStates.hasUnreadPrivateChannel(channel.id),
			unread: ReadStates.getPrivateChannelUnreadCount(channel.id),
		}))
		.sort(byFreshness)
		.slice(0, LIMIT);
}

const RowButton = observer(({row, direct}: {row: Row; direct: boolean}) => {
	const {i18n} = useLingui();
	const {channel} = row;
	const open = () => selectChannel(direct ? ME : (channel.guildId ?? undefined), channel.id);
	return (
		<button type="button" className={styles.row} onClick={open}>
			<span className={styles.icon}>{initials(row.place)}</span>
			<span className={styles.names}>
				{direct ? (
					<span className={styles.title}>{row.place}</span>
				) : (
					<>
						<span className={styles.title}>#{channel.name}</span>
						<span className={styles.place}>{row.place}</span>
					</>
				)}
			</span>
			{row.mentions > 0 ? (
				<span className={styles.mentions}>{i18n._(MENTIONS, {count: row.mentions})}</span>
			) : (
				row.fresh && (
					<span className={styles.unread}>
						{row.unread > 0 ? i18n._(NEW, {count: row.unread}) : i18n._(UNREAD)}
					</span>
				)
			)}
		</button>
	);
});

export const HomeCatchUp = observer(() => {
	const {i18n} = useLingui();
	const communities = unreadInCommunities();
	const direct = recentDirect();
	if (communities.length === 0 && direct.length === 0) return null;
	return (
		<section className={styles.catchUp}>
			<h2 className={styles.heading}>{i18n._(CATCH_UP)}</h2>
			{communities.length > 0 && (
				<div className={styles.group}>
					<h3 className={styles.subheading}>{i18n._(IN_COMMUNITIES)}</h3>
					{communities.map((row) => (
						<RowButton key={row.channel.id} row={row} direct={false} />
					))}
				</div>
			)}
			{direct.length > 0 && (
				<div className={styles.group}>
					<h3 className={styles.subheading}>{i18n._(DIRECT)}</h3>
					{direct.map((row) => (
						<RowButton key={row.channel.id} row={row} direct />
					))}
				</div>
			)}
		</section>
	);
});
