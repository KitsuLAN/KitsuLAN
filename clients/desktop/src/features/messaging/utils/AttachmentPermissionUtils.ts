// SPDX-License-Identifier: AGPL-3.0-or-later

import type {Channel} from '@app/features/channel/models/Channel';
import Permission from '@app/features/permissions/state/Permission';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';

export function canAttachFilesInChannel(channel: Channel): boolean {
	// KitsuLAN: файлов в сообщениях нет до Ш6 (Р67) — ни вставки, ни перетаскивания, ни голосовых.
	if (!KitsulanCapabilities.attachments) return false;
	return channel.isPrivate() || Permission.can(Permissions.ATTACH_FILES, channel);
}
