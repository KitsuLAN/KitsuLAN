// SPDX-License-Identifier: AGPL-3.0-or-later
// Новостные каналы (Р359): источник копии публикации по id сообщения — для карточки источника Fluxer
// (`/channels/:id/messages/:id/crosspost-source`) и для отписки по id подписки (`DELETE /webhooks/:id`):
// какой канал-получатель у подписки, мост узнаёт из списка подписок и ответа на подписку.

import type {CrosspostInfo} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

const MAX = 2048;
const sources = new Map<string, CrosspostInfo>();
const followChannels = new Map<string, bigint>();

/** Запомнить источник копии (переводчик сообщений). */
export function rememberCrosspost(messageId: string, info: CrosspostInfo): void {
	sources.delete(messageId);
	sources.set(messageId, info);
	if (sources.size > MAX) sources.delete(sources.keys().next().value as string);
}

export const crosspostOf = (messageId: string): CrosspostInfo | undefined => sources.get(messageId);

/** Канал-получатель подписки (`follow_id` — id «вебхука» Fluxer). */
export function rememberFollow(followId: string, channelId: bigint): void {
	followChannels.set(followId, channelId);
}

export const followChannel = (followId: string): bigint | undefined => followChannels.get(followId);

export function forgetFollow(followId: string): void {
	followChannels.delete(followId);
}
