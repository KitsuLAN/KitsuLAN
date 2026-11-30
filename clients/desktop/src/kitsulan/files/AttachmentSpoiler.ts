// SPDX-License-Identifier: AGPL-3.0-or-later
// Спойлер вложения после отправки (Р290) — пункт меню вложения рядом с «Изменить замещающий текст»
// Fluxer: у автора и у того, кто управляет сообщениями канала, для любого файла. Запрос — та же правка
// сообщения Fluxer, что у замещающего текста (прежний текст и список вложений), мост отдаёт её ядру
// командой `EditAttachment`; сообщение не помечается изменённым.

import {Endpoints} from '@app/features/app/constants/Endpoints';
import type {Message} from '@app/features/messaging/models/MessagingMessage';
import {http} from '@app/features/platform/transport/RestTransport';
import {MessageAttachmentFlags} from '@fluxer/constants/src/ChannelConstants';
import {msg} from '@lingui/core/macro';

export const HIDE_UNDER_SPOILER = msg({
	message: 'Mark as spoiler',
	comment: 'Menu item of a sent attachment: hide it under a spoiler.',
});
export const REMOVE_SPOILER = msg({
	message: 'Remove spoiler',
	comment: 'Menu item of a sent attachment hidden under a spoiler: show it openly.',
});
export const SPOILER_FAILED = msg({
	message: 'Could not change the spoiler',
	comment: 'Error toast when marking a sent attachment as a spoiler or removing the spoiler failed.',
});

export const isSpoiler = (flags: number | undefined): boolean =>
	((flags ?? 0) & MessageAttachmentFlags.IS_SPOILER) !== 0;

/** Спрятать вложение `attachmentId` под спойлер или открыть; остальные вложения — как есть. */
export async function setAttachmentSpoiler(message: Message, attachmentId: string, spoiler: boolean): Promise<void> {
	const attachments = message.attachments.map((attachment) => {
		if (attachment.id !== attachmentId) return {id: attachment.id};
		const flags = attachment.flags ?? 0;
		return {
			id: attachment.id,
			flags: spoiler ? flags | MessageAttachmentFlags.IS_SPOILER : flags & ~MessageAttachmentFlags.IS_SPOILER,
		};
	});
	await http.patch(Endpoints.CHANNEL_MESSAGE(message.channelId, message.id), {
		body: {content: message.content, attachments},
	});
}
