// SPDX-License-Identifier: AGPL-3.0-or-later
// Клей догонки и хранилищ сообщений Fluxer: что он уже знает о канале и как сменить окно канала.

import ChannelPins from '@app/features/channel/state/ChannelPins';
import Channels from '@app/features/channel/state/Channels';
import * as MessageCommands from '@app/features/messaging/commands/MessageCommands';
import Messages from '@app/features/messaging/state/MessagingMessages';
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
