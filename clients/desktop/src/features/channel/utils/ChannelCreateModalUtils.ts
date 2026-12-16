// SPDX-License-Identifier: AGPL-3.0-or-later

import * as ChannelCommands from '@app/features/channel/commands/ChannelCommands';
import type {Channel} from '@app/features/channel/models/Channel';
import {getForumChannelTypeOptions} from '@app/features/forum/utils/ForumChannelTypeOptions';
import {selectChannel} from '@app/features/navigation/commands/NavigationCommands';
import ThreadGuilds from '@app/features/threads/state/ThreadGuilds';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {ThreadPermissionFlags} from '@fluxer/constants/src/ThreadPermissionUtils';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
// KitsuLAN: «Релизы» — когда на сервере включены публичные файлы (Р307).
import {currentPublicFiles} from '@app/kitsulan/instance/InstanceFiles';
import {
	ChannelTypes,
	GUILD_TEXT_BASED_CHANNEL_TYPES,
	isGuildVoiceLikeChannelType,
	Permissions,
} from '@fluxer/constants/src/ChannelConstants';
import {
	VOICE_CHANNEL_BITRATE_DEFAULT,
	VOICE_CHANNEL_CONNECTION_LIMIT_DEFAULT,
} from '@fluxer/constants/src/LimitConstants';
import {STAGE_LIMITS} from '@fluxer/constants/src/StageConstants';
import {THREAD_ONLY_CHANNEL_TYPES} from '@fluxer/constants/src/ThreadConstants';
import type {I18n, MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';

export interface FormInputs {
	name: string;
	url: string | null;
	type: string;
}

export interface DuplicateChannelFormInputs {
	name: string;
}

export interface DuplicateChannelOptions {
	closeModal?: boolean;
}

export interface ChannelTypeOption {
	value: number;
	name: string;
	desc: string;
}

const TEXT_TYPE_DESCRIPTOR = msg({
	message: 'Text',
	comment: 'Channel type option in the create channel modal.',
});
const TEXT_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Send messages, images, GIFs and emoji',
	comment: 'One-line description of the text channel type in the create channel modal.',
});
const ANNOUNCEMENT_TYPE_DESCRIPTOR = msg({
	message: 'Announcement',
	comment: 'Channel type option in the create channel modal.',
});
const ANNOUNCEMENT_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Post updates other communities can follow',
	comment: 'One-line description of the announcement channel type in the create channel modal.',
});
const VOICE_TYPE_DESCRIPTOR = msg({
	message: 'Voice',
	comment: 'Channel type option in the create channel modal.',
});
const VOICE_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Hang out with voice, video and screen share',
	comment: 'One-line description of the voice channel type in the create channel modal.',
});
const STAGE_TYPE_DESCRIPTOR = msg({
	message: 'Stage',
	comment:
		'Channel type option in the create channel modal. A stage channel is a voice channel where a few speakers talk and everyone else listens.',
});
const STAGE_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Host talks and events for a large audience',
	comment: 'One-line description of the stage channel type in the create channel modal.',
});
const LINK_TYPE_DESCRIPTOR = msg({
	message: 'Link',
	comment: 'Channel type option in the create channel modal.',
});
const LINK_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Shortcut to an external website',
	comment: 'One-line description of the link channel type in the create channel modal.',
});

// KitsuLAN: «Релизы» (Р307) — версии модов, клиентов и хотфиксов с публичными файлами.
const RELEASES_TYPE_DESCRIPTOR = msg({
	message: 'Releases',
	comment: 'Channel type option in the create channel modal (KitsuLAN): versions of mods, game clients and hotfixes.',
});
const RELEASES_TYPE_DESC_DESCRIPTOR = msg({
	message: 'Publish versions of files anyone can download, even without an account',
	comment: 'One-line description of the release channel type in the create channel modal (KitsuLAN).',
});

// KitsuLAN: виды каналов ядра (категория создаётся своим окном); «Релизы» — когда на сервере включены
// публичные файлы (Р307); новости — Р359 (`Capabilities.newsChannels`).
const KITSULAN_CHANNEL_TYPES: ReadonlySet<number> = new Set([ChannelTypes.GUILD_TEXT, ChannelTypes.GUILD_VOICE]);
const CHANNEL_TYPE_OPTIONS: ReadonlyArray<{value: number; name: MessageDescriptor; desc: MessageDescriptor}> = [
	{value: ChannelTypes.GUILD_TEXT, name: TEXT_TYPE_DESCRIPTOR, desc: TEXT_TYPE_DESC_DESCRIPTOR},
	{value: ChannelTypes.GUILD_VOICE, name: VOICE_TYPE_DESCRIPTOR, desc: VOICE_TYPE_DESC_DESCRIPTOR},
	{value: ChannelTypes.GUILD_RELEASES, name: RELEASES_TYPE_DESCRIPTOR, desc: RELEASES_TYPE_DESC_DESCRIPTOR},
	{value: ChannelTypes.GUILD_ANNOUNCEMENT, name: ANNOUNCEMENT_TYPE_DESCRIPTOR, desc: ANNOUNCEMENT_TYPE_DESC_DESCRIPTOR},
	{value: ChannelTypes.GUILD_LINK, name: LINK_TYPE_DESCRIPTOR, desc: LINK_TYPE_DESC_DESCRIPTOR},
];

const BROADCAST_TYPE_OPTION = {
	value: ChannelTypes.GUILD_BROADCAST,
	name: msg`Stream channel`,
	desc: msg`One host, viewers and a temporary chat without avatars`,
};

const STAGE_TYPE_OPTION = {
	value: ChannelTypes.GUILD_STAGE_VOICE,
	name: STAGE_TYPE_DESCRIPTOR,
	desc: STAGE_TYPE_DESC_DESCRIPTOR,
};

export function getChannelTypeOptions(
	i18n: I18n,
	{forums = false, stages = false}: {forums?: boolean; stages?: boolean} = {},
): Array<ChannelTypeOption> {
	const source = stages
		? [...CHANNEL_TYPE_OPTIONS.slice(0, 2), STAGE_TYPE_OPTION, BROADCAST_TYPE_OPTION, ...CHANNEL_TYPE_OPTIONS.slice(2)]
		: CHANNEL_TYPE_OPTIONS;
	const kinds = source.filter(
		(option) =>
			KITSULAN_CHANNEL_TYPES.has(option.value) ||
			(option.value === ChannelTypes.GUILD_RELEASES && currentPublicFiles()) ||
			(option.value === ChannelTypes.GUILD_ANNOUNCEMENT && KitsulanCapabilities.newsChannels) ||
			(option.value === ChannelTypes.GUILD_LINK && KitsulanCapabilities.linkChannels) ||
			((option.value === ChannelTypes.GUILD_STAGE_VOICE || option.value === ChannelTypes.GUILD_BROADCAST) && KitsulanCapabilities.extraChannelTypes),
	);
	const options = kinds.map((option) => ({
		value: option.value,
		name: i18n._(option.name),
		desc: i18n._(option.desc),
	}));
	if (!forums || !KitsulanCapabilities.forums) return options;
	return [...options, ...getForumChannelTypeOptions(i18n)];
}

export interface ChannelCreateOverwrite {
	id: string;
	type: 0 | 1;
}

export function buildPrivateChannelOverwrites(
	guildId: string,
	channelType: number,
	members: ReadonlyArray<ChannelCreateOverwrite>,
): Array<{id: string; type: 0 | 1; allow: string; deny: string}> {
	const access = isGuildVoiceLikeChannelType(channelType)
		? Permissions.VIEW_CHANNEL | Permissions.CONNECT
		: Permissions.VIEW_CHANNEL;
	return [
		{id: guildId, type: 0, allow: '0', deny: Permissions.VIEW_CHANNEL.toString()},
		...members.map((member) => ({id: member.id, type: member.type, allow: access.toString(), deny: '0'})),
	];
}

function defaultBitrateForType(channelType: number): number | null {
	if (channelType === ChannelTypes.GUILD_VOICE) return VOICE_CHANNEL_BITRATE_DEFAULT;
	if (channelType === ChannelTypes.GUILD_STAGE_VOICE || channelType === ChannelTypes.GUILD_BROADCAST) return STAGE_LIMITS.DEFAULT_BITRATE;
	return null;
}

export async function createChannel(
	guildId: string,
	data: FormInputs,
	parentId?: string,
	permissionOverwrites?: Array<{id: string; type: 0 | 1; allow: string; deny: string}>,
	feedbackRole?: string,
): Promise<void> {
	const channelType = Number(data.type);
	if (
		THREAD_ONLY_CHANNEL_TYPES.has(channelType) &&
		(!KitsulanCapabilities.forums || !ThreadGuilds.isActive(guildId))
	) return;
	if (feedbackRole !== undefined) {
		if (channelType !== ChannelTypes.GUILD_FORUM || !feedbackRole || feedbackRole === guildId) {
			throw new Error(t('Выберите роль тестировщика', 'Choose a tester role'));
		}
		const grants = Permissions.VIEW_CHANNEL | Permissions.READ_MESSAGE_HISTORY |
			Permissions.SEND_MESSAGES | ThreadPermissionFlags.SEND_MESSAGES_IN_THREADS;
		permissionOverwrites = [
			{id: guildId, type: 0, allow: '0', deny: Permissions.VIEW_CHANNEL.toString()},
			{id: feedbackRole, type: 0, allow: grants.toString(), deny: '0'},
		];
	}
	const channel = await ChannelCommands.create(guildId, {
		...(feedbackRole && {
			kitsulan_feedback: true,
			topic: t('Одна ошибка — один пост. Сначала поищите похожие отчёты. Добавьте шаги, ожидаемый и фактический результат. Отчёты видят тестировщики и администраторы сообщества.',
				'One bug per post. Search for similar reports first. Include steps, expected and actual results. Testers and community administrators can read reports.'),
		}),
		name: data.name,
		url: channelType === ChannelTypes.GUILD_LINK ? data.url : null,
		type: channelType,
		parent_id: parentId || null,
		bitrate: defaultBitrateForType(channelType),
		user_limit: isGuildVoiceLikeChannelType(channelType) ? 0 : null,
		voice_connection_limit: channelType === ChannelTypes.GUILD_VOICE ? VOICE_CHANNEL_CONNECTION_LIMIT_DEFAULT : null,
		...(permissionOverwrites ? {permission_overwrites: permissionOverwrites} : {}),
	});
	if (GUILD_TEXT_BASED_CHANNEL_TYPES.has(channel.type) || THREAD_ONLY_CHANNEL_TYPES.has(channel.type)) {
		setTimeout(() => {
			selectChannel(guildId, channel.id);
		}, 50);
	}
	ModalCommands.pop();
}

export async function duplicateChannel(
	guildId: string,
	sourceChannel: Channel,
	data: DuplicateChannelFormInputs,
	options: DuplicateChannelOptions = {},
): Promise<void> {
	const {closeModal = true} = options;
	if (
		THREAD_ONLY_CHANNEL_TYPES.has(sourceChannel.type) &&
		(!KitsulanCapabilities.forums || !ThreadGuilds.isActive(guildId))
	) return;
	const channel = await ChannelCommands.create(guildId, {
		name: data.name,
		url: sourceChannel.type === ChannelTypes.GUILD_LINK ? sourceChannel.url : null,
		type: sourceChannel.isBroadcast() ? ChannelTypes.GUILD_BROADCAST : sourceChannel.type,
		parent_id: sourceChannel.parentId,
		bitrate: isGuildVoiceLikeChannelType(sourceChannel.type) ? sourceChannel.bitrate : null,
		user_limit: isGuildVoiceLikeChannelType(sourceChannel.type) ? sourceChannel.userLimit : null,
		voice_connection_limit: sourceChannel.type === ChannelTypes.GUILD_VOICE ? sourceChannel.voiceConnectionLimit : null,
		permission_overwrites: Object.values(sourceChannel.permissionOverwrites).map((overwrite) => ({
			id: overwrite.id,
			type: overwrite.type === 1 ? 1 : 0,
			allow: overwrite.allow.toString(),
			deny: overwrite.deny.toString(),
		})),
	});
	if (GUILD_TEXT_BASED_CHANNEL_TYPES.has(channel.type)) {
		setTimeout(() => {
			selectChannel(guildId, channel.id);
		}, 50);
	}
	if (closeModal) {
		ModalCommands.pop();
	}
}

export function getDuplicateChannelDefaultValues(sourceChannel: Channel): DuplicateChannelFormInputs {
	return {
		name: sourceChannel.name ?? '',
	};
}

export function getDefaultValues(): Partial<FormInputs> {
	return {
		type: ChannelTypes.GUILD_TEXT.toString(),
	};
}
