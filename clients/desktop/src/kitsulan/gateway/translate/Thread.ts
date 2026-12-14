// SPDX-License-Identifier: AGPL-3.0-or-later
// Ветки (Р360): ветка ядра → канал-ветка Fluxer, участие в ветке → участник ветки Fluxer.

import {idOrNull, isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {guildMember} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import type {TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {id} from '@app/kitsulan/rest/Convert';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {ChannelFlags, THREAD_MEMBER_COUNT_DISPLAY_CAP, ThreadMemberFlags} from '@fluxer/constants/src/ThreadConstants';
import type {ThreadChannelResponse} from '@fluxer/schema/src/domains/channel/ChannelSchemas';
import type {ThreadMemberResponse} from '@fluxer/schema/src/domains/channel/ThreadSchemas';
import {
	type Thread,
	ThreadKind,
	type ThreadMember,
	type ThreadMemberEntry,
	ThreadNotify,
} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';

type ThreadType =
	| typeof ChannelTypes.PUBLIC_THREAD
	| typeof ChannelTypes.PRIVATE_THREAD
	| typeof ChannelTypes.ANNOUNCEMENT_THREAD;

const THREAD_TYPES: Readonly<Record<ThreadKind, ThreadType>> = {
	[ThreadKind.UNSPECIFIED]: ChannelTypes.PUBLIC_THREAD,
	[ThreadKind.PUBLIC]: ChannelTypes.PUBLIC_THREAD,
	[ThreadKind.PRIVATE]: ChannelTypes.PRIVATE_THREAD,
	[ThreadKind.ANNOUNCEMENT]: ChannelTypes.ANNOUNCEMENT_THREAD,
};

export const threadType = (kind: ThreadKind): ThreadType => THREAD_TYPES[kind] ?? ChannelTypes.PUBLIC_THREAD;

/** Вид ветки Fluxer → ядро; не ветка — undefined. */
export function threadKindOf(type: unknown): ThreadKind | undefined {
	switch (type) {
		case ChannelTypes.PUBLIC_THREAD:
			return ThreadKind.PUBLIC;
		case ChannelTypes.PRIVATE_THREAD:
			return ThreadKind.PRIVATE;
		case ChannelTypes.ANNOUNCEMENT_THREAD:
			return ThreadKind.ANNOUNCEMENT;
		default:
			return undefined;
	}
}

const NOTIFY_FLAGS: Readonly<Record<ThreadNotify, number>> = {
	[ThreadNotify.UNSPECIFIED]: 0,
	[ThreadNotify.ALL]: ThreadMemberFlags.ALL_MESSAGES,
	[ThreadNotify.MENTIONS]: ThreadMemberFlags.ONLY_MENTIONS,
	[ThreadNotify.NONE]: ThreadMemberFlags.NO_MESSAGES,
};

/** Участие в ветке — участник ветки Fluxer: писал ли (`HAS_INTERACTED`) и уведомления ветки. */
export function threadMember(member: ThreadMember): ThreadMemberResponse {
	return {
		id: id(member.threadId),
		user_id: id(member.userId),
		join_timestamp: isoFromMs(member.joinedAtMs),
		flags: (member.interacted ? ThreadMemberFlags.HAS_INTERACTED : 0) | (NOTIFY_FLAGS[member.notify] ?? 0),
		muted: member.muted,
		mute_config: member.muted
			? {
					end_time: member.mutedUntilMs !== 0n ? isoFromMs(member.mutedUntilMs) : null,
					selected_time_window: 0,
				}
			: null,
	};
}

/** Участник ветки со своей карточкой в сообществе — для списков участников ветки. */
export function threadMemberWithGuild(entry: ThreadMemberEntry, context: TranslateContext) {
	const member = entry.threadMember;
	if (member === undefined) return null;
	const user = entry.user ?? context.user(member.userId);
	return {
		...threadMember(member),
		member:
			entry.member !== undefined
				? guildMember(entry.member, user !== undefined ? userCard(user) : unknownUser(member.userId))
				: null,
	};
}

/**
 * Ветка — канал-ветка Fluxer: канал ветки — `parent_id`, создатель — `owner_id`, архив и блокировка —
 * `thread_metadata`; своё участие — `member`. Число участников Fluxer показывает не больше 50.
 */
export function threadChannel(thread: Thread): ThreadChannelResponse {
	const type = threadType(thread.kind);
	return {
		id: id(thread.threadId),
		guild_id: id(thread.guildId),
		parent_id: id(thread.parentId),
		owner_id: idOrNull(thread.ownerId),
		type,
		name: thread.name,
		last_message_id: idOrNull(thread.lastMessageId),
		rate_limit_per_user: Math.ceil(thread.slowmodeMs / 1000),
		flags: thread.pinned ? ChannelFlags.PINNED : 0,
		applied_tags: thread.appliedTags.map(id),
		thread_metadata: {
			archived: thread.archived,
			auto_archive_duration: thread.autoArchiveMinutes,
			archive_timestamp: isoFromMs(thread.archivedAtMs),
			locked: thread.locked,
			...(type === ChannelTypes.PRIVATE_THREAD && {invitable: thread.invitable}),
			create_timestamp: isoFromMs(thread.createdAtMs),
		},
		message_count: thread.messageCount,
		total_message_sent: thread.totalMessageSent,
		member_count: Math.min(thread.memberCount, THREAD_MEMBER_COUNT_DISPLAY_CAP),
		...(thread.selfMember !== undefined && {member: threadMember(thread.selfMember)}),
	};
}
