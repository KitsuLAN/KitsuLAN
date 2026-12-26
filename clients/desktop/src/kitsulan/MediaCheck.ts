// SPDX-License-Identifier: AGPL-3.0-or-later
import {MessageAttachmentFlags} from '@fluxer/constants/src/ChannelConstants';

export function needsMediaWarning(flags: number): boolean {
	return (flags & (MessageAttachmentFlags.MEDIA_UNVERIFIED | MessageAttachmentFlags.MEDIA_FLAGGED)) !== 0;
}
