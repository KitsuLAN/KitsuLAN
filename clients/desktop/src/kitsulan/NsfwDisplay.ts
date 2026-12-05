// SPDX-License-Identifier: AGPL-3.0-or-later

import UserSettings from '@app/features/user/state/UserSettings';
import {SensitiveMediaFilterLevel} from '@fluxer/constants/src/UserConstants';
import {msg} from '@lingui/core/macro';

/**
 * Как показывать каналы NSFW (Р41, Р82) — настройка аккаунта `nsfw_display`. У Fluxer она живёт в
 * фильтре чувствительного содержимого для сообществ (`UserSettings.sensitiveContentGuildFilter`,
 * перевод — `gateway/translate/AccountSettings.ts`): SHOW — показать, канал открывается сразу; BLUR —
 * предупредить, перед первым открытием предупреждение Fluxer (`GuildMatureContentAgree`); BLOCK —
 * скрыть, канала нет в списке. Отметка NSFW — у самого канала или всего сообщества (Р364), без наследования от
 * категории.
 */
export type NsfwDisplay = 'show' | 'warn' | 'hide';

export function nsfwDisplay(): NsfwDisplay {
	switch (UserSettings.sensitiveContentGuildFilter) {
		case SensitiveMediaFilterLevel.SHOW:
			return 'show';
		case SensitiveMediaFilterLevel.BLOCK:
			return 'hide';
		default:
			return 'warn';
	}
}

/**
 * Каналы для списка сообщества: при «скрыть» — без NSFW. Канал NSFW, если отмечен сам или отмечено всё сообщество
 * (паритет 2.3, Р364).
 */
export function listedChannels<T extends {readonly nsfw: boolean}>(
	channels: ReadonlyArray<T>,
	guild: {readonly nsfw: boolean},
	display: NsfwDisplay = nsfwDisplay(),
): ReadonlyArray<T> {
	if (display !== 'hide') return channels;
	return guild.nsfw ? [] : channels.filter((channel) => !channel.nsfw);
}

// Подписи строки настройки: смысл у KitsuLAN другой, чем у фильтра медиа Fluxer.
export const NSFW_INTRO = msg({
	message: 'Channels marked NSFW are not safe for work. Choose how they appear on all your devices.',
	comment: 'Introduction at the top of the sensitive content settings in KitsuLAN, where the only option is NSFW channels.',
});
export const NSFW_CHANNELS = msg({
	message: 'NSFW channels',
	comment: 'Label of the setting that controls how channels marked NSFW are shown.',
});
export const NSFW_CHANNELS_DESCRIPTION = msg({
	message: 'Show them right away, warn before opening, or hide them from the channel list.',
	comment: 'Helper text under "NSFW channels". Matches the three options: Show, Warn, Hide.',
});
export const NSFW_SHOW = msg({
	message: 'Show',
	context: 'nsfw-display',
	comment: 'NSFW channels option: open them right away. One of three options (Show, Warn, Hide).',
});
export const NSFW_WARN = msg({
	message: 'Warn',
	context: 'nsfw-display',
	comment: 'NSFW channels option: show a warning before opening. One of three options (Show, Warn, Hide).',
});
export const NSFW_HIDE = msg({
	message: 'Hide',
	context: 'nsfw-display',
	comment: 'NSFW channels option: leave them out of the channel list. One of three options (Show, Warn, Hide).',
});
