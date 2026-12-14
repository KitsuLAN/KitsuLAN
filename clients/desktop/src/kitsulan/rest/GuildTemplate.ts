// SPDX-License-Identifier: AGPL-3.0-or-later

import {corePermissions} from '@app/kitsulan/gateway/translate/Common';
import {TemplateSchema} from '@app/kitsulan/rest/TemplateSchema';
import {ChannelTypes, Permissions} from '@fluxer/constants/src/ChannelConstants';
import {SystemChannelFlags} from '@fluxer/constants/src/GuildConstants';
import {ChannelKind, VerificationLevel} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {NotificationLevel} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import * as v from 'valibot';

const kinds = new Map<number, ChannelKind>([
	[ChannelTypes.GUILD_TEXT, ChannelKind.TEXT],
	[ChannelTypes.GUILD_ANNOUNCEMENT, ChannelKind.NEWS],
	[ChannelTypes.GUILD_CATEGORY, ChannelKind.CATEGORY],
	[ChannelTypes.GUILD_VOICE, ChannelKind.VOICE],
	[ChannelTypes.GUILD_STAGE_VOICE, ChannelKind.VOICE],
] as const);

const levels = [VerificationLevel.NONE, VerificationLevel.LOW, VerificationLevel.MEDIUM, VerificationLevel.HIGH];
// Биты расширений KitsuLAN не должны включаться из внешнего шаблона.
const local = Permissions.VIDEO | Permissions.PUBLISH_FILES | Permissions.SHARE_TORRENTS;
const permissions = (mask: string | number) => corePermissions(BigInt(mask) & ~local);

export function guildTemplate(value: unknown) {
	const parsed = v.safeParse(TemplateSchema, value);
	if (!parsed.success) return null;
	const t = parsed.output;
	if ((t.verification_level ?? 0) > 4 || (t.default_message_notifications ?? 0) > 1) return null;

	const roles = [];
	const roleNumbers = new Map<string, number>();
	let everyonePermissions: bigint | undefined;
	let hasEveryone = false;
	for (const r of t.roles) {
		const id = String(r.id);
		if (roleNumbers.has(id)) return null;
		const mask = r.permissions_new ?? r.permissions;
		if (r.name === '@everyone' || id === '0') {
			if (hasEveryone) return null;
			hasEveryone = true;
			everyonePermissions = mask === undefined ? undefined : permissions(mask);
			roleNumbers.set(id, 0);
		} else {
			roles.push({
				name: r.name,
				permissions: permissions(mask ?? 0),
				color: r.color,
				hoist: r.hoist,
				mentionable: r.mentionable,
			});
			roleNumbers.set(id, roles.length);
		}
	}
	if (roles.length >= 250) return null;
	if (!hasEveryone) roleNumbers.set('0', 0);

	const supported = t.channels.flatMap((c) => {
		const kind = kinds.get(c.type);
		return kind === undefined ? [] : [{...c, kind}];
	}).sort((a, b) => a.position - b.position);
	const numbers = new Map(supported.map((c, i) => [String(c.id), i + 1]));
	if (numbers.size !== supported.length) return null;
	const channels = [];
	for (const c of supported) {
		const parent = c.parent_id == null ? 0 : numbers.get(String(c.parent_id));
		if (parent === undefined) return null;
		const overwrites = [];
		for (const o of c.permission_overwrites ?? []) {
			if (o.type !== 0) continue;
			const role = roleNumbers.get(String(o.id));
			if (role === undefined) return null;
			overwrites.push({role, allow: permissions(o.allow), deny: permissions(o.deny)});
		}
		channels.push({
			kind: c.kind, name: c.name, parent, topic: c.topic ?? '', nsfw: c.nsfw ?? false,
			slowmodeMs: (c.rate_limit_per_user ?? 0) * 1000, bitrate: c.bitrate ?? 0, userLimit: c.user_limit ?? 0,
			overwrites,
		});
	}
	return {
		everyonePermissions, roles, channels,
		systemChannel: numbers.get(String(t.system_channel_id)) ?? 0,
		afkChannel: numbers.get(String(t.afk_channel_id)) ?? 0,
		afkTimeoutS: t.afk_timeout,
		suppressJoinNotices: Boolean((t.system_channel_flags ?? 0) & SystemChannelFlags.SUPPRESS_JOIN_NOTIFICATIONS),
		verificationLevel: levels[Math.min(t.verification_level ?? 0, 3)],
		defaultNotificationLevel: t.default_message_notifications === 1 ? NotificationLevel.MENTIONS : NotificationLevel.ALL,
		explicitContentFilter: t.explicit_content_filter,
	};
}
