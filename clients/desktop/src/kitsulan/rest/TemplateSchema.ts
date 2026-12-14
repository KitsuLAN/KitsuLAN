// SPDX-License-Identifier: AGPL-3.0-or-later

import * as v from 'valibot';

const TemplateEntityId = v.union([
	v.pipe(v.number(), v.safeInteger(), v.minValue(0)),
	v.pipe(v.string(), v.regex(/^\d{1,64}$/)),
]);
const PermissionBitfield = TemplateEntityId;
const OverwriteType = v.pipe(
	v.picklist([0, 1, '0', '1', 'role', 'member']),
	v.transform((value) => {
		if (typeof value === 'string') {
			if (value === 'role') return 0;
			if (value === 'member') return 1;
			return Number(value);
		}
		return value;
	}),
);
const uint = v.pipe(v.number(), v.safeInteger(), v.minValue(0), v.maxValue(0xffffffff));
const emojiName = v.nullish(v.pipe(v.string(), v.maxLength(64)));
const TemplateChannelSchema = v.object({
	id: TemplateEntityId,
	type: v.number(),
	name: v.nullish(v.string(), ''),
	topic: v.nullish(v.string()),
	url: v.nullish(v.pipe(v.string(), v.maxLength(2048))),
	position: v.number(),
	parent_id: v.nullish(TemplateEntityId),
	bitrate: v.nullish(uint),
	user_limit: v.nullish(uint),
	voice_connection_limit: v.nullish(v.number()),
	nsfw: v.nullish(v.boolean()),
	rate_limit_per_user: v.nullish(v.pipe(uint, v.maxValue(21600))),
	available_tags: v.nullish(v.pipe(v.array(v.object({
		name: v.pipe(v.string(), v.minLength(1), v.maxLength(50)),
		moderated: v.nullish(v.boolean()),
		emoji_name: emojiName,
	})), v.maxLength(20))),
	default_reaction_emoji: v.nullish(v.object({emoji_name: emojiName})),
	default_sort_order: v.nullish(v.picklist([0, 1])),
	default_forum_layout: v.nullish(v.picklist([0, 1, 2])),
	default_tag_setting: v.nullish(v.picklist(['match_all', 'match_some'])),
	default_auto_archive_duration: v.nullish(v.picklist([0, 60, 1440, 4320, 10080])),
	default_thread_rate_limit_per_user: v.nullish(v.pipe(uint, v.maxValue(21600))),
	flags: v.nullish(uint),
	permission_overwrites: v.nullish(
		v.pipe(
			v.array(v.object({id: TemplateEntityId, type: OverwriteType, allow: PermissionBitfield, deny: PermissionBitfield})),
			v.maxLength(250),
		),
	),
});
const TemplateRoleSchema = v.object({
	id: TemplateEntityId,
	name: v.nullish(v.string(), ''),
	permissions: v.optional(PermissionBitfield),
	permissions_new: v.optional(PermissionBitfield),
	color: v.optional(uint),
	hoist: v.optional(v.boolean()),
	mentionable: v.optional(v.boolean()),
	unicode_emoji: v.nullish(v.string()),
});
export const TemplateSchema = v.object({
	name: v.string(),
	description: v.nullish(v.string()),
	verification_level: v.optional(uint),
	default_message_notifications: v.optional(uint),
	explicit_content_filter: v.optional(uint),
	system_channel_id: v.nullish(TemplateEntityId),
	afk_channel_id: v.nullish(TemplateEntityId),
	afk_timeout: v.optional(uint),
	system_channel_flags: v.optional(uint),
	roles: v.pipe(v.array(TemplateRoleSchema), v.maxLength(250)),
	channels: v.pipe(v.array(TemplateChannelSchema), v.maxLength(500)),
});
export const GuildTemplateResponseSchema = v.object({
	code: v.string(),
	name: v.string(),
	serialized_source_guild: TemplateSchema,
});
