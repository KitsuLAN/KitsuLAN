// SPDX-License-Identifier: AGPL-3.0-or-later
// Сообщения.

import {NOTIFICATION_NSFW} from '@app/kitsulan/push/NotificationFlags';
import {isoFromId, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import type {ReactionEmojiData, TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {memberFields} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {mayBeOffNode, rememberNodeCopy} from '@app/kitsulan/files/NodeCopies';
import {rememberRelease} from '@app/kitsulan/releases/ReleaseMessages';
import {rememberTorrents} from '@app/kitsulan/torrents/TrackedTorrents';
import {rememberCrosspost} from '@app/kitsulan/news/Crossposts';
import {threadChannel} from '@app/kitsulan/gateway/translate/Thread';
import {ServerMessageFlags} from '@fluxer/constants/src/ThreadConstants';
import {id, userPartial} from '@app/kitsulan/rest/Convert';
import {CROSSPOST_SOURCE_DELETED_CONTENT} from '@fluxer/constants/src/AnnouncementConstants';
import {
	EmbedMediaFlags,
	MessageAttachmentFlags,
	MessageEmbedTypes,
	MessageFlags,
	MessageReferenceTypes,
	MessageTypes,
} from '@fluxer/constants/src/ChannelConstants';
import type {EmbedMedia, MessageEmbed} from '@fluxer/schema/src/domains/message/EmbedSchemas';
import type {
	MessageAttachment,
	MessageMention,
	MessageReaction,
	MessageReference,
	MessageSnapshot,
	MessageStickerItem,
	Message as WireMessage,
} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {Member} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {
	type Attachment,
	type CallInfo,
	type ChannelFollowInfo,
	type CrosspostInfo,
	type Embed,
	EmbedKind,
	type ForwardedMessage,
	type Message,
	MessageKind,
	type MessageSticker,
	type Reaction,
	type ReplyPreview,
} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

const CUSTOM_EMOJI = /^<(a?):(\w{1,32}):(\d{1,19})>$/;

/**
 * Эмодзи реакции ядра: Unicode-эмодзи строкой — у Fluxer `name` без `id`; свой эмодзи сообщества
 * `<:name:id>` (Р292) — с `id` и `animated`.
 */
export function reactionEmoji(emoji: string): ReactionEmojiData {
	const custom = CUSTOM_EMOJI.exec(emoji);
	if (custom === null) return {id: null, name: emoji};
	const [, animated, name = '', emojiId = ''] = custom;
	return {id: emojiId, name, animated: animated === 'a'};
}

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
 *
 * Срок и закреп большого файла на узле (Ш6г) у Fluxer негде хранить — они уходят в `NodeCopies`. Срок
 * вышел — копии на узле может уже не быть: файл идёт карточкой без размеров кадра, без плеера.
 *
 * `list` — вложения сообщения или снимка пересылки (Р351): файлы снимка лежат в неймспейсе канала
 * пересылки, адреса и id — как у её собственных.
 */
function mediaCheckFlags(file: Attachment): number {
	if (file.mediaCheck === 'unverified') return MessageAttachmentFlags.MEDIA_UNVERIFIED;
	return file.mediaCheck === 'sensitive' ? MessageAttachmentFlags.MEDIA_FLAGGED : 0;
}

function attachments(message: Message, list: ReadonlyArray<Attachment>, known: Parties): Array<MessageAttachment> {
	const result: Array<MessageAttachment> = [];
	list.forEach((attachment, index) => {
		const hex = hexOf(attachment.blake3);
		const url = known.attachmentUrl(message.guildId, message.channelId, hex);
		if (url === null) return;
		const copy = {nodeUntilMs: Number(attachment.nodeUntilMs), pinned: attachment.pinnedToNode};
		const large = copy.pinned || copy.nodeUntilMs > 0;
		if (large) rememberNodeCopy(id(message.messageId), hex, copy);
		const playable = !large || !mayBeOffNode(copy);
		result.push({
			id: id(message.messageId + BigInt(index)),
			filename: attachment.fileName,
			...(attachment.mimeType !== '' && {content_type: attachment.mimeType}),
			content_hash: hex,
			size: Number(attachment.sizeBytes),
			url,
			proxy_url: url,
			...(playable &&
				attachment.width > 0 &&
				attachment.height > 0 && {width: attachment.width, height: attachment.height}),
			...(attachment.thumbhash.length > 0 && {placeholder: base64Of(attachment.thumbhash)}),
			...(attachment.description !== '' && {description: attachment.description}),
			nsfw: attachment.sensitive,
			flags:
				mediaCheckFlags(attachment) |
				(attachment.spoiler ? MessageAttachmentFlags.IS_SPOILER : 0) |
				(attachment.sensitive ? MessageAttachmentFlags.CONTAINS_EXPLICIT_MEDIA : 0),
		});
	});
	return result;
}

export function messageFileHashes(message: Message): Array<string> {
	const hashes = new Set<string>();
	for (const part of [message, message.forward]) {
		if (!part) continue;
		const files = [...part.attachments, ...part.embeds.flatMap(e => [e.image, e.thumbnail, e.authorIcon, e.footerIcon])];
		for (const file of files) {
			if (file?.blake3.length === 32) hashes.add(hexOf(file.blake3));
		}
	}
	return [...hashes];
}

export const hasFiles = (message: Message): boolean => messageFileHashes(message).length > 0;

/** Картинка превью — файл неймспейса сообщения (Р223), по тому же билету, что вложения. */
function embedMedia(message: Message, image: Attachment, known: Parties): EmbedMedia | undefined {
	if (image.width === 0 || image.height === 0) return undefined;
	const hex = hexOf(image.blake3);
	const url = known.attachmentUrl(message.guildId, message.channelId, hex);
	if (url === null) return undefined;
	return {
		url,
		proxy_url: url,
		...(image.mimeType !== '' && {content_type: image.mimeType}),
		content_hash: hex,
		width: image.width,
		height: image.height,
		...(image.thumbhash.length > 0 && {placeholder: base64Of(image.thumbhash)}),
		nsfw: image.sensitive,
		flags: mediaCheckFlags(image) | (image.sensitive ? EmbedMediaFlags.CONTAINS_EXPLICIT_MEDIA : 0),
	};
}

/**
 * Превью ссылок ядра (Ш6в) в вид Fluxer. Картинка — `thumbnail`: у ссылки Fluxer ставит её сбоку, у
 * статьи и картинки — большой. У карточки-картинки ни текста, ни сайта: так Fluxer рисует её одной
 * картинкой, без рамки. Убранные превью (Р226) — флаг `SUPPRESS_EMBEDS`, карточек нет — и у снимка
 * пересылки (Р351): `list` — превью сообщения или снимка.
 */
function embeds(message: Message, list: ReadonlyArray<Embed>, known: Parties): Array<MessageEmbed> {
	const result: Array<MessageEmbed> = [];
	if (message.embedsSuppressed) return result;
	for (const embed of list) {
		const media = (file?: Attachment) => file && embedMedia(message, file, known);
		const image = media(embed.image);
		const thumbnail = embed.rich ? media(embed.thumbnail) : image;
		const icon = (file?: Attachment) => {
			const url = !file?.sensitive && media(file)?.url;
			return url ? {icon_url: url, proxy_icon_url: url} : {};
		};
		if (embed.kind === EmbedKind.IMAGE) {
			if (thumbnail !== undefined) result.push({type: MessageEmbedTypes.IMAGE, url: embed.url, nsfw: thumbnail.nsfw, thumbnail});
			continue;
		}
		result.push({
			type: embed.rich ? MessageEmbedTypes.RICH : embed.kind === EmbedKind.ARTICLE ? MessageEmbedTypes.ARTICLE : MessageEmbedTypes.LINK,
			...(embed.url && {url: embed.url}),
			...(embed.rich && {
				fields: embed.fields.map(({name, value, inline}) => ({name, value, inline})),
				...(image && {image}),
				...(embed.authorName && {author: {name: embed.authorName, ...(embed.authorUrl && {url: embed.authorUrl}), ...icon(embed.authorIcon)}}),
				...(embed.footerText && {footer: {text: embed.footerText, ...icon(embed.footerIcon)}}),
				...(embed.timestamp && {timestamp: embed.timestamp}),
			}),
			...(embed.title !== '' && {title: embed.title}),
			...(embed.description !== '' && {description: embed.description}),
			...(embed.color !== undefined && {color: embed.color}),
			...(embed.siteName !== '' && {provider: {name: embed.siteName}}),
			...(thumbnail !== undefined && {thumbnail}),
			...((thumbnail || image) && {nsfw: Boolean(thumbnail?.nsfw || image?.nsfw)}),
		});
	}
	return result;
}

/** Сообщение для Fluxer. Время создания — из snowflake. */
export function wireMessage(message: Message, source: MessageParties, context: TranslateContext): WireMessage {
	return translateWith(parties(source, context), message);
}

/**
 * Первое сообщение ветки из сообщения (Р360), как его собирает сервер Fluxer: id и автор — исходного,
 * текста нет, ссылка — на исходное в канале ветки. Исходного нет (удалено, истории канала не прочесть) —
 * `referenced_message` null, автор — создатель ветки.
 */
export function threadStarterMessage(
	thread: {readonly threadId: bigint; readonly guildId: bigint; readonly parentId: bigint; readonly ownerId: bigint},
	starter: Message | undefined,
	source: MessageParties,
	context: TranslateContext,
): WireMessage {
	const known = parties(source, context);
	const referenced = starter !== undefined ? translateWith(known, starter) : null;
	const head = {
		messageId: thread.threadId,
		guildId: thread.guildId,
		channelId: thread.threadId,
		authorId: starter?.authorId ?? thread.ownerId,
	};
	return {
		...base(head, known),
		type: MessageTypes.THREAD_STARTER_MESSAGE,
		content: '',
		mention_everyone: false,
		mentions: [],
		mention_roles: [],
		attachments: [],
		embeds: [],
		reactions: [],
		message_reference: {
			guild_id: id(thread.guildId),
			channel_id: id(thread.parentId),
			message_id: id(thread.threadId),
			type: MessageReferenceTypes.DEFAULT,
		},
		referenced_message: referenced,
	};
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

/**
 * Вид Fluxer: звонок (Р284), версия релиза (Р307), подписка канала (Р359), ветка создана, участник ветки
 * добавлен или убран (Р360 — у Fluxer это «участник добавлен» и «убран»), ответ или обычное.
 */
function messageType(message: Message): number {
	switch (message.kind) {
		case MessageKind.CALL:
			return MessageTypes.CALL;
		case MessageKind.RELEASE:
			return MessageTypes.KITSULAN_RELEASE;
		case MessageKind.CHANNEL_FOLLOW:
			return MessageTypes.CHANNEL_FOLLOW_ADD;
		case MessageKind.THREAD_CREATED:
			return MessageTypes.THREAD_CREATED;
		case MessageKind.THREAD_MEMBER_ADDED:
			return MessageTypes.RECIPIENT_ADD;
		case MessageKind.THREAD_MEMBER_REMOVED:
			return MessageTypes.RECIPIENT_REMOVE;
		case MessageKind.THREAD_RENAMED:
			return MessageTypes.CHANNEL_NAME_CHANGE;
		// Участник вошёл (паритет 2.3, Р364): Fluxer рисует приветствие по автору.
		case MessageKind.MEMBER_JOINED:
			return MessageTypes.USER_JOIN;
		default:
			return message.replyTo !== undefined ? MessageTypes.REPLY : MessageTypes.DEFAULT;
	}
}

/**
 * Текст для Fluxer (Р359): у подписки канала — «Сообщество #канал» (Fluxer пишет «добавил(а) {content} в этот
 * канал»); у копии с удалённым исходным — текст сервера Fluxer: блок текста Fluxer рисует только непустой, а
 * поверх показывает свою надпись по флагу `SOURCE_MESSAGE_DELETED`.
 */
function contentOf(message: Message, follow: ChannelFollowInfo | undefined): string {
	if (follow !== undefined) return sourceName(follow.guildName, follow.channelName);
	// «Создана ветка» и новое имя ветки (Р360): Fluxer пишет «начал(а) ветку {content}» и «сменил(а)
	// название на {content}».
	if (message.kind === MessageKind.THREAD_CREATED || message.kind === MessageKind.THREAD_RENAMED) {
		return message.threadNotice?.name ?? '';
	}
	if (message.crosspost?.sourceDeleted === true) return CROSSPOST_SOURCE_DELETED_CONTENT;
	return message.content;
}

/** Источник новостей (Р359) — как имя вебхука подписки Fluxer: «Сообщество #канал». */
const sourceName = (guildName: string, channelName: string): string => `${guildName} #${channelName}`;

/**
 * Флаги Fluxer: убранные превью; опубликовано подписчикам, копия и её удалённое исходное (Р359); из
 * сообщения создана ветка (Р360).
 */
function flagsOf(message: Message): number {
	let flags = message.embedsSuppressed ? MessageFlags.SUPPRESS_EMBEDS : 0;
	if (message.notificationNsfw) flags |= NOTIFICATION_NSFW;
	if (message.thread !== undefined) flags |= ServerMessageFlags.HAS_THREAD;
	// Упоминание ролей в ветке добавило не всех (Р360).
	if (message.threadRolesCapped) flags |= ServerMessageFlags.FAILED_TO_MENTION_SOME_ROLES_IN_THREAD;
	if (message.published) flags |= MessageFlags.CROSSPOSTED;
	if (message.crosspost !== undefined) {
		flags |= MessageFlags.IS_CROSSPOST;
		if (message.crosspost.sourceDeleted) flags |= MessageFlags.SOURCE_MESSAGE_DELETED;
	}
	return flags;
}

/**
 * Копия публикации (Р359) — сообщение вебхука подписки, как у Fluxer: автор — «Сообщество #канал» со
 * значком сообщества (картинка Kitsunebi, как у аватаров), ссылка — на исходное.
 */
function crosspostFields(info: CrosspostInfo) {
	const author: UserPartial = {
		...userPartial(undefined),
		id: id(info.followId),
		username: sourceName(info.guildName, info.channelName),
		global_name: null,
		avatar: info.guildIconBlake3.length > 0 ? hexOf(info.guildIconBlake3) : null,
		bot: true,
	};
	return {
		author,
		webhook_id: id(info.followId),
		message_reference: {
			guild_id: id(info.guildId),
			channel_id: id(info.channelId),
			message_id: id(info.messageId),
			type: MessageReferenceTypes.DEFAULT,
		},
	};
}

/** Стикеры (Р292): картинку Fluxer строит по id (`/stickers/{id}` ядра). */
const stickers = (list: ReadonlyArray<MessageSticker>): Array<MessageStickerItem> =>
	list.map((sticker) => ({id: id(sticker.stickerId), name: sticker.name, animated: sticker.animated}));

/**
 * Пересылка (Р351): ссылка Fluxer вида FORWARD — на то, что переслали (у пересылки пересылки — на неё),
 * снимок — `message_snapshots`. Упоминания снимка — id: карточки людей ядро кладёт рядом с сообщением.
 */
function forwardReference(forward: ForwardedMessage): MessageReference {
	return {
		message_id: id(forward.messageId),
		channel_id: id(forward.channelId),
		...(forward.guildId !== 0n && {guild_id: id(forward.guildId)}),
		type: MessageReferenceTypes.FORWARD,
	};
}

function snapshot(message: Message, forward: ForwardedMessage, known: Parties): MessageSnapshot {
	return {
		type: MessageTypes.DEFAULT,
		content: forward.content,
		timestamp: isoFromMs(forward.createdAtMs),
		...(forward.editedAtMs !== 0n && {edited_timestamp: isoFromMs(forward.editedAtMs)}),
		mentions: forward.mentionUserIds.map(id),
		mention_roles: forward.mentionRoleIds.map(id),
		attachments: attachments(message, forward.attachments, known),
		embeds: embeds(message, forward.embeds, known),
		...(forward.stickers.length > 0 && {stickers: stickers(forward.stickers)}),
		flags: 0,
	};
}

/** Звонок в сообщении-звонке: кто побывал в голосе и когда кончился; идёт — без конца. */
const callInfo = (call: CallInfo) => ({
	participants: call.participantIds.map(id),
	ended_timestamp: call.endedAtMs !== 0n ? isoFromMs(call.endedAtMs) : null,
});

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
	// Версия релиза (Р307) — карточке, по id сообщения.
	if (message.kind === MessageKind.RELEASE && message.release !== undefined)
		rememberRelease(id(message.messageId), id(message.guildId), id(message.channelId), message.release);
	// Чужие торренты (Р357) — блоку трекера сообщества, по id сообщения.
	rememberTorrents(id(message.messageId), message.torrents, message.attachments);
	// Источник копии (Р359) — карточке источника, по id сообщения.
	if (message.crosspost !== undefined) rememberCrosspost(id(message.messageId), message.crosspost);
	const follow = message.kind === MessageKind.CHANNEL_FOLLOW ? message.follow : undefined;
	const notice = threadNoticeFields(message, known);
	return {
		...base(headOf(message), known),
		...(message.visitInsertedAtMs > 0n && {timestamp: isoFromMs(message.visitInsertedAtMs)}),
		flags: flagsOf(message),
		type: messageType(message),
		...(message.call !== undefined && message.kind === MessageKind.CALL && {call: callInfo(message.call)}),
		...(authorMember !== undefined && message.guildId !== 0n && {member: memberFields(authorMember)}),
		content: contentOf(message, follow),
		pinned: message.pinnedAtMs !== 0n,
		reactions: reactions(message.reactions),
		...(message.editedAtMs !== 0n && {edited_timestamp: isoFromMs(message.editedAtMs)}),
		mention_everyone: message.mentionEveryone,
		mentions,
		mention_roles: message.mentionRoleIds.map(id),
		attachments: attachments(message, message.attachments, known),
		embeds: embeds(message, message.embeds, known),
		...(message.stickers.length > 0 && {stickers: stickers(message.stickers)}),
		...(nonce !== undefined && {nonce}),
		...(reply !== undefined && {
			message_reference: messageReference(message, reply),
			referenced_message: referencedMessage(message, reply, known),
		}),
		...(message.forward !== undefined && {
			message_reference: forwardReference(message.forward),
			message_snapshots: [snapshot(message, message.forward, known)],
		}),
		...(message.crosspost !== undefined && crosspostFields(message.crosspost)),
		...(message.webhookId > 0n && {
			webhook_id: id(message.webhookId),
			author: {...userPartial(undefined), id: id(message.webhookId), username: message.webhookName, global_name: null, bot: true},
		}),
		...(follow !== undefined && {
			message_reference: {
				guild_id: id(follow.guildId),
				channel_id: id(follow.channelId),
				type: MessageReferenceTypes.DEFAULT,
			},
		}),
		...(message.thread !== undefined && {thread: threadChannel(message.thread)}),
		...notice,
	};
}

/**
 * Системные сообщения веток (Р360), как у сервера Fluxer: «создана ветка» ссылается на ветку без id
 * сообщения; «добавлен» и «убран» — человек в упоминаниях.
 */
function threadNoticeFields(message: Message, known: Parties) {
	const notice = message.threadNotice;
	if (notice === undefined) return {};
	if (message.kind === MessageKind.THREAD_CREATED) {
		return {
			message_reference: {
				guild_id: id(message.guildId),
				channel_id: id(notice.threadId),
				type: MessageReferenceTypes.DEFAULT,
			},
		};
	}
	if (message.kind === MessageKind.THREAD_RENAMED) return {};
	return notice.userId !== 0n ? {mentions: [card(known, notice.userId)]} : {};
}
