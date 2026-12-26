// SPDX-License-Identifier: AGPL-3.0-or-later
// Клей догонки и хранилищ сообщений Fluxer: что он уже знает о канале, как сменить окно канала и
// как показать головы каналов вне фокуса (пассивный режим, Р367).

import ChannelPins from '@app/features/channel/state/ChannelPins';
import Channels from '@app/features/channel/state/Channels';
import * as MessageCommands from '@app/features/messaging/commands/MessageCommands';
import Messages from '@app/features/messaging/state/MessagingMessages';
import ReadStates from '@app/features/read_state/state/ReadStates';
import QuickSwitcher from '@app/features/search/state/QuickSwitcher';
import type {KnownChannelMessages, LatestPage} from '@app/kitsulan/gateway/translate/Changes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';

/** Знание Fluxer о канале на эту минуту — читать в момент применения, а не приёма догонки. */
export function knownChannelMessages(channelId: string): KnownChannelMessages {
	const window = Messages.getCachedMessages(channelId);
	const lastMessageId = Channels.getChannel(channelId)?.lastMessageId ?? null;
	return {
		has: (messageId) => window?.has(messageId) ?? false,
		lastMessageId: lastMessageId === null ? null : snowflake(lastMessageId),
	};
}

/** В архиве и без подписки на ветку позиция чтения не приходит в Synced. */
export function restoreThreadCursor(channelId: string, cursor: bigint): void {
	if (cursor <= 0n || ReadStates.getIfExists(channelId)?.ackedManually) return;
	ReadStates.handleMessageAck({channelId, messageId: cursor.toString(), manual: false});
}

/** Сообщение, каким его сейчас показывает Fluxer; нет в окне — `undefined`. */
export function knownMessage(channelId: string, messageId: string): WireMessage | undefined {
	return Messages.getMessage(channelId, messageId)?.toJSON();
}

/**
 * Окно канала у Fluxer — заново, с присланной последней страницы (как ответ истории). Закрепы за
 * пропуск могли смениться у сообщений вне страницы: список закреплённых перечитается при открытии.
 */
export function replaceWithLatestPage(page: LatestPage): void {
	MessageCommands.applyLatestPage(page.channelId, page.messages, page.hasMoreBefore);
	ChannelPins.handleChannelPinsUpdate(page.channelId, null);
}

/** У Fluxer — окно канала до последних сообщений, которое он показывает как есть, без перечитывания. */
function hasLiveNewestWindow(channelId: string): boolean {
	const window = Messages.getCachedMessages(channelId);
	return window !== undefined && window.ready && window.length > 0 && !window.cached && window.hasNewestMessages();
}

/**
 * Головы каналов вне фокуса одного сообщества (`ChannelHeads`, Р367): `channels` — канал → последнее
 * сообщение. Непрочитанное загорается по состоянию прочтения Fluxer. Последнее сообщение самого канала
 * сдвигается, только если живого окна у Fluxer нет: такое окно догонит ядро, когда канал войдёт в
 * фокус, а новое от правки вне окна догонка отличает по последнему сообщению, которое Fluxer видел до
 * пропуска (`knownChannelMessages`). Поэтому не `PASSIVE_UPDATES` Fluxer: он ещё и помечает окно
 * устаревшим — при открытии Fluxer выбросил бы его и перечитал последнюю страницу поверх догонки.
 */
export function applyChannelHeads(guildId: string, channels: Record<string, string>): void {
	const withoutWindow: Record<string, string> = {};
	for (const [channelId, lastMessageId] of Object.entries(channels)) {
		if (!hasLiveNewestWindow(channelId)) withoutWindow[channelId] = lastMessageId;
	}
	if (Channels.handlePassiveLastMessageUpdates({guildId, channels: withoutWindow})) QuickSwitcher.recomputeIfOpen();
	ReadStates.handlePassiveLastMessageUpdates(channels, guildId);
}
