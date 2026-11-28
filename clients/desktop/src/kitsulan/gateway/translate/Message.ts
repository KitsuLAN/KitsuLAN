// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения.

import {isoFromId, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import type {ReactionEmojiData, TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {memberFields} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {id} from '@app/kitsulan/rest/Convert';
import {MessageAttachmentFlags, MessageReferenceTypes, MessageTypes} from '@fluxer/constants/src/ChannelConstants';
import type {
	MessageAttachment,
	MessageMention,
	MessageReaction,
	MessageReference,
	Message as WireMessage,
} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {Member} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {Message, Reaction, ReplyPreview} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

/** Эмодзи реакции ядра — Unicode-эмодзи строкой; у Fluxer это `name` без `id`. */
export const reactionEmoji = (emoji: string): ReactionEmojiData => ({id: null, name: emoji});

/** Сводка реакций: порядок появления и `me` глазами получателя — как их считает ядро (Р75). */
const reactions = (list: ReadonlyArray<Reaction>): Array<MessageReaction> =>
	list.map((reaction) => ({
		emoji: reactionEmoji(reaction.emoji),
		count: reaction.count,
		...(reaction.me && {me: true as const}),
	}));

/** Пользователи и участники, которых ядро кладёт рядом с сообщением (Р20). */
export interface MessageParties {
	readonly users: ReadonlyArray<User>;
	readonly members: ReadonlyArray<Member>;
}

interface Parties {
	user(userId: bigint): User | undefined;
	member(userId: bigint): Member | undefined;
	fluxerNonce(nonce: bigint): string | undefined;
	attachmentUrl(guildId: bigint, channelId: bigint, hex: string): string | null;
}

function parties(source: MessageParties, context: TranslateContext): Parties {
	const users = new Map(source.users.map((user) => [user.userId, user]));
	const members = new Map(source.members.map((member) => [member.userId, member]));
	return {
		user: (userId) => users.get(userId) ?? context.user(userId),
		member: (userId) => members.get(userId),
		fluxerNonce: (nonce) => context.fluxerNonce(nonce),
		attachmentUrl: (guildId, channelId, hex) => context.attachmentUrl(guildId, channelId, hex),
	};
}

function card(known: Parties, userId: bigint): UserPartial {
	const user = known.user(userId);
	return user !== undefined ? userCard(user) : unknownUser(userId);
}

/** Чьё сообщение и где: общее у сообщения и у того, на которое ответили. */
interface Head {
	readonly messageId: bigint;
	readonly guildId: bigint;
	readonly channelId: bigint;
	readonly authorId: bigint;
}

const headOf = (message: Message): Head => ({
	messageId: message.messageId,
	guildId: message.guildId,
	channelId: message.channelId,
	authorId: message.authorId,
});

function base(head: Head, known: Parties) {
	return {
		id: id(head.messageId),
		channel_id: id(head.channelId),
		...(head.guildId !== 0n && {guild_id: id(head.guildId)}),
		author: card(known, head.authorId),
		flags: 0,
		pinned: false,
		tts: false,
		timestamp: isoFromId(head.messageId),
	};
}

/**
 * Сообщение, на которое ответили: у ядра — краткий пересказ (`ReplyPreview`), у Fluxer — целое
 * сообщение. Удалённое — null, как у Fluxer.
 */
function referencedMessage(message: Message, reply: ReplyPreview, known: Parties): WireMessage | null {
	if (reply.deleted) return null;
	return {
		...base({...headOf(message), messageId: reply.messageId, authorId: reply.authorId}, known),
		type: MessageTypes.DEFAULT,
		content: reply.contentPreview,
		mention_everyone: false,
		mentions: [],
		mention_roles: [],
	};
}

function messageReference(message: Message, reply: ReplyPreview): MessageReference {
	return {
		message_id: id(reply.messageId),
		channel_id: id(message.channelId),
		...(message.guildId !== 0n && {guild_id: id(message.guildId)}),
		type: MessageReferenceTypes.DEFAULT,
	};
}

const hexOf = (bytes: Uint8Array): string => Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
const base64Of = (bytes: Uint8Array): string => btoa(String.fromCharCode(...bytes));

/**
 * Вложения ядра (Ш6а) в вид Fluxer. Адрес один и для ленты, и для просмотра: Fluxer просит размер
 * параметрами адреса, уменьшенную копию по ним выбирает Kitsunebi (Р210). Своих id у вложений ядра
 * нет — id от id сообщения и номера. Без узла Kitsunebi вложения не показываются.
 */
function attachments(message: Message, known: Parties): Array<MessageAttachment> {
	const result: Array<MessageAttachment> = [];
	message.attachments.forEach((attachment, index) => {
		const hex = hexOf(attachment.blake3);
		const url = known.attachmentUrl(message.guildId, message.channelId, hex);
		if (url === null) return;
		result.push({
			id: id(message.messageId + BigInt(index)),
			filename: attachment.fileName,
			...(attachment.mimeType !== '' && {content_type: attachment.mimeType}),
			content_hash: hex,
			size: Number(attachment.sizeBytes),
			url,
			proxy_url: url,
			...(attachment.width > 0 && attachment.height > 0 && {width: attachment.width, height: attachment.height}),
			...(attachment.thumbhash.length > 0 && {placeholder: base64Of(attachment.thumbhash)}),
			...(attachment.description !== '' && {description: attachment.description}),
			flags: attachment.spoiler ? MessageAttachmentFlags.IS_SPOILER : 0,
		});
	});
	return result;
}

/** Сообщение для Fluxer. Время создания — из snowflake. */
export function wireMessage(message: Message, source: MessageParties, context: TranslateContext): WireMessage {
	return translateWith(parties(source, context), message);
}

/** Пачка сообщений (история, догонка) с её людьми — новые первыми, как их отдаёт API Fluxer. */
export function wireMessagesNewestFirst(
	messages: ReadonlyArray<Message>,
	source: MessageParties,
	context: TranslateContext,
): Array<WireMessage> {
	const known = parties(source, context);
	const result: Array<WireMessage> = [];
	for (let i = messages.length - 1; i >= 0; i--) result.push(translateWith(known, messages[i]));
	return result;
}

function translateWith(known: Parties, message: Message): WireMessage {
	const authorMember = known.member(message.authorId);
	// Nonce ядра — свой, случайный: у Fluxer он с точностью до миллисекунды и совпадает у
	// сообщений, отправленных в одну миллисекунду. Fluxer узнаёт своё сообщение по своему nonce.
	const nonce = message.nonce !== 0n ? known.fluxerNonce(message.nonce) : undefined;
	const mentions: Array<MessageMention> = [];
	for (const userId of message.mentionUserIds) {
		const user = known.user(userId);
		if (user === undefined) continue;
		const member = known.member(userId);
		mentions.push({...userCard(user), ...(member !== undefined && {member: memberFields(member)})});
	}
	const reply = message.replyTo;
	return {
		...base(headOf(message), known),
		type: reply !== undefined ? MessageTypes.REPLY : MessageTypes.DEFAULT,
		...(authorMember !== undefined && message.guildId !== 0n && {member: memberFields(authorMember)}),
		content: message.content,
		pinned: message.pinnedAtMs !== 0n,
		reactions: reactions(message.reactions),
		...(message.editedAtMs !== 0n && {edited_timestamp: isoFromMs(message.editedAtMs)}),
		mention_everyone: message.mentionEveryone,
		mentions,
		mention_roles: message.mentionRoleIds.map(id),
		attachments: attachments(message, known),
		...(nonce !== undefined && {nonce}),
		...(reply !== undefined && {
			message_reference: messageReference(message, reply),
			referenced_message: referencedMessage(message, reply, known),
		}),
	};
}
