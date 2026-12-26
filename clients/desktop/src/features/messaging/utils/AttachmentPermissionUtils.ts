// SPDX-License-Identifier: AGPL-3.0-or-later

import type {Channel} from '@app/features/channel/models/Channel';
import Permission from '@app/features/permissions/state/Permission';
import Users from '@app/features/user/state/Users';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';

export function canAttachFilesInChannel(channel: Channel): boolean {
	if (!KitsulanCapabilities.attachments) return false;
	const peer = channel.getRecipientId();
	if (peer && Users.getUser(peer)?.bot) return false;
	return channel.isPrivate() || Permission.can(Permissions.ATTACH_FILES, channel);
}
