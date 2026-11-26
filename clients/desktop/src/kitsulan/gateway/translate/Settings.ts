// SPDX-License-Identifier: AGPL-3.0-or-later
// Настройки уведомлений: строки ядра (гильдия, каналы) → настройки гильдии Fluxer. Обратно — уровни
// (`coreLevel`) для моста (`rest/NotificationRoutes.ts`).

import type {ChannelOverride, GatewayGuildSettings} from '@app/features/user/state/UserGuildSettings';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {id} from '@app/kitsulan/rest/Convert';
import {ME} from '@fluxer/constants/src/AppConstants';
import {MessageNotifications} from '@fluxer/constants/src/NotificationConstants';
import {NotificationLevel, type NotificationSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

// «Наследовать» у ядра и у Fluxer значит одно: канал — как гильдия, гильдия — как её умолчание.
const LEVELS: Readonly<Record<NotificationLevel, number>> = {
	[NotificationLevel.UNSPECIFIED]: MessageNotifications.INHERIT,
	[NotificationLevel.ALL]: MessageNotifications.ALL_MESSAGES,
	[NotificationLevel.MENTIONS]: MessageNotifications.ONLY_MENTIONS,
	[NotificationLevel.NONE]: MessageNotifications.NO_MESSAGES,
};

const level = (value: NotificationLevel): number => LEVELS[value] ?? MessageNotifications.INHERIT;

/** Уровень Fluxer → уровень ядра; незнакомый — undefined. */
export function coreLevel(value: unknown): NotificationLevel | undefined {
	const pair = Object.entries(LEVELS).find(([, fluxer]) => fluxer === value);
	return pair === undefined ? undefined : (Number(pair[0]) as NotificationLevel);
}

const muteConfig = (row: NotificationSettings): {end_time: string} | null =>
	row.muted && row.mutedUntilMs > 0n ? {end_time: isoFromMs(row.mutedUntilMs)} : null;

function channelOverride(row: NotificationSettings): ChannelOverride {
	return {
		channel_id: id(row.channelId),
		collapsed: row.collapsed,
		message_notifications: level(row.level),
		muted: row.muted,
		mute_config: muteConfig(row),
	};
}

/**
 * Настройки гильдии целиком: Fluxer заменяет переопределения каналов списком, поэтому событие
 * несёт все строки гильдии, а не одну изменённую. Гильдия 0 — личные каналы (`@me`).
 */
export function guildSettings(guildId: bigint, rows: ReadonlyArray<NotificationSettings>): GatewayGuildSettings {
	const guildRow = rows.find((row) => row.channelId === 0n);
	return {
		guild_id: guildId === 0n ? ME : id(guildId),
		message_notifications: guildRow !== undefined ? level(guildRow.level) : MessageNotifications.INHERIT,
		muted: guildRow?.muted ?? false,
		mute_config: guildRow !== undefined ? muteConfig(guildRow) : null,
		suppress_everyone: guildRow?.suppressEveryone ?? false,
		suppress_roles: guildRow?.suppressRoles ?? false,
		// Без значка непрочитанного, но с упоминаниями — значок «только упоминания» у Fluxer.
		unread_badges: guildRow?.hideUnreadBadge ? MessageNotifications.ONLY_MENTIONS : null,
		hide_muted_channels: guildRow?.hideMutedChannels ?? false,
		channel_overrides: rows.filter((row) => row.channelId !== 0n).map(channelOverride),
	};
}

/** Строки снимка по гильдиям. */
export function guildSettingsList(rows: ReadonlyArray<NotificationSettings>): Array<GatewayGuildSettings> {
	const byGuild = new Map<bigint, Array<NotificationSettings>>();
	for (const row of rows) {
		const list = byGuild.get(row.guildId);
		if (list === undefined) byGuild.set(row.guildId, [row]);
		else list.push(row);
	}
	return Array.from(byGuild, ([guildId, list]) => guildSettings(guildId, list));
}

/** Строки гильдии после изменения одной строки. */
export function withRow(
	rows: ReadonlyArray<NotificationSettings>,
	row: NotificationSettings,
): Array<NotificationSettings> {
	return [...rows.filter((other) => other.channelId !== row.channelId), row];
}
