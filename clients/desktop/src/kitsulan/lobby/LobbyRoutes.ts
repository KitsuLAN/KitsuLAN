// SPDX-License-Identifier: AGPL-3.0-or-later
// Адрес и имя лобби сообщества (Ш5.4в2, Р168): по образцу страницы участников Fluxer. Отдельно от
// страницы лобби: дерево каналов берёт их отсюда, а страница грузится лениво.

import {msg} from '@lingui/core/macro';

export const LOBBY = msg({message: 'Lobby', comment: 'Community lobby: the start page of a community.'});

export const LOBBY_SEGMENT = 'lobby';

export function lobbyPath(guildId: string): string {
	return `/channels/${guildId}/${LOBBY_SEGMENT}`;
}

/** Открыто лобби сообщества: на телефоне это экран содержимого, как канал. */
export function isLobbyPath(pathname: string, guildId: string): boolean {
	return pathname === lobbyPath(guildId);
}
