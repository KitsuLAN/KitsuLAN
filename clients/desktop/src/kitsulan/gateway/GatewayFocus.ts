// SPDX-License-Identifier: AGPL-3.0-or-later
// Фокус сессии шлюза (Р367): режим, открытое сообщество и каналы на виду — ядру при каждой смене.
// В пассивном режиме сервер шлёт полностью только каналы фокуса; канал с загруженной историей,
// отставший вне фокуса, ядро догоняет, когда он входит в фокус.

import Channels from '@app/features/channel/state/Channels';
import SelectedChannel from '@app/features/navigation/state/SelectedChannel';
import SelectedGuild from '@app/features/navigation/state/SelectedGuild';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import FrameChats from '@app/kitsulan/shell/FrameChats';

/** Фокус строками Fluxer — чтобы реакция сравнивала его по содержимому. */
export interface GatewayFocus {
	readonly passive: boolean;
	/** Открытое сообщество; null — личные сообщения или ничего. */
	readonly guildId: string | null;
	/** Открытый канал первым, за ним чаты рядом и чат в отдельном окне. Ядро берёт первые 4. */
	readonly channelIds: ReadonlyArray<string>;
}

const SNOWFLAKE = /^\d+$/;

const snowflakeOrNull = (value: string | null | undefined): string | null =>
	value != null && SNOWFLAKE.test(value) ? value : null;

export function gatewayFocus(): GatewayFocus {
	const current = snowflakeOrNull(SelectedChannel.currentChannelId);
	const ids = new Set<string>();
	if (current !== null) ids.add(current);
	if (FrameChats.split) {
		for (const channelId of FrameChats.channelIds) if (SNOWFLAKE.test(channelId)) ids.add(channelId);
	}
	const popout = snowflakeOrNull(FrameChats.popoutChannelId);
	if (popout !== null) ids.add(popout);
	// Сообщество канала, а не выбранное: «Избранное» показывает каналы разных сообществ.
	const channelGuild = current !== null ? Channels.getChannel(current)?.guildId : undefined;
	return {
		passive: PassiveMode.on,
		guildId: snowflakeOrNull(channelGuild ?? SelectedGuild.selectedGuildId),
		channelIds: [...ids],
	};
}
