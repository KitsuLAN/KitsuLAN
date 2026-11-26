// SPDX-License-Identifier: AGPL-3.0-or-later
// Догонка канала (`GetChannelChanges`) → события Fluxer или свежая последняя страница.

import {type Dispatch, dispatch, type TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {wireMessage, wireMessagesNewestFirst} from '@app/kitsulan/gateway/translate/Message';
import {id} from '@app/kitsulan/rest/Convert';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import type {ChannelChanges, ChannelTooLong} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

/** Что Fluxer уже знает о канале. Его хранилища читает клей сокета, а не переводчик. */
export interface KnownChannelMessages {
	/** Сообщение есть у Fluxer. */
	has(messageId: string): boolean;
	/** Последнее сообщение канала, которое Fluxer видел до пропуска; null — не видел ни одного. */
	readonly lastMessageId: bigint | null;
}

/** Канал догонки: у удаления в ответе нет ни гильдии, ни канала. */
export interface ChangedChannel {
	readonly guildId: bigint;
	readonly channelId: bigint;
}

/**
 * Изменения канала по порядку `pts`. Изменённое сообщение у ядра одно на создание и правку;
 * Fluxer различает их: знакомое ему — правка, незнакомое и новее его последнего — новое (с
 * уведомлением и непрочитанным), незнакомое и старше — правка вне загруженного окна, её покажет
 * история, когда до неё дойдут.
 */
export function channelChanges(
	changes: ChannelChanges,
	where: ChangedChannel,
	known: KnownChannelMessages,
	context: TranslateContext,
): Array<Dispatch> {
	const parties = {users: changes.users, members: changes.members};
	const place = {channel_id: id(where.channelId), ...(where.guildId !== 0n && {guild_id: id(where.guildId)})};
	const createdHere = new Set<string>();
	const result: Array<Dispatch> = [];
	let pinsUnknown = false;
	for (const change of changes.changes) {
		const kind = change.kind;
		if (kind.case === 'upserted') {
			const message = wireMessage(kind.value, parties, context);
			if (known.has(message.id) || createdHere.has(message.id)) {
				result.push(dispatch('MESSAGE_UPDATE', message));
			} else if (known.lastMessageId === null || kind.value.messageId > known.lastMessageId) {
				createdHere.add(message.id);
				result.push(dispatch('MESSAGE_CREATE', message));
				pinsUnknown ||= message.pinned;
			} else {
				pinsUnknown = true;
			}
		} else if (kind.case === 'deleted') {
			const ids = kind.value.messageIds;
			if (ids.length === 1) result.push(dispatch('MESSAGE_DELETE', {id: id(ids[0]), ...place}));
			else if (ids.length > 1) result.push(dispatch('MESSAGE_DELETE_BULK', {ids: ids.map(id), ...place}));
		}
	}
	// Закреп знакомого сообщения Fluxer правит по MESSAGE_UPDATE. Сообщение вне окна или новое
	// закреплённое список закреплённых не догонит — пусть перечитает его, когда откроют.
	if (pinsUnknown) result.push(dispatch('CHANNEL_PINS_UPDATE', {channel_id: place.channel_id}));
	return result;
}

/** Последняя страница канала для Fluxer — вместо его окна сообщений. */
export interface LatestPage {
	readonly channelId: string;
	/** Новые первыми, как ответ истории Fluxer. */
	readonly messages: Array<WireMessage>;
	readonly hasMoreBefore: boolean;
}

/**
 * Изменений больше, чем стоит догонять (`ChannelTooLong`): канал начинается заново с последних
 * сообщений. Есть ли старше — ядро не говорит; Fluxer спросит историю и узнает.
 */
export function latestPage(channelId: bigint, tooLong: ChannelTooLong, context: TranslateContext): LatestPage {
	return {
		channelId: id(channelId),
		messages: wireMessagesNewestFirst(tooLong.messages, tooLong, context),
		hasMoreBefore: tooLong.messages.length > 0,
	};
}
