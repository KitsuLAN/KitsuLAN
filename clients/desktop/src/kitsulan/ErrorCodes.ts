// SPDX-License-Identifier: AGPL-3.0-or-later
/**
 * Отказы ядра, для которых у Fluxer нет своего кода: мост отдаёт их этими кодами, а интерфейс
 * Fluxer узнаёт их на своих швах.
 */
export const KitsulanErrorCodes = {
	/** В канале уже `MAX_CHANNEL_PINS` закреплённых сообщений. */
	MAX_PINS: 'KITSULAN_MAX_PINS',
} as const;

/** Сколько сообщений можно закрепить в одном канале (transport.md § 2.3). */
export const MAX_CHANNEL_PINS = 50;
