// SPDX-License-Identifier: AGPL-3.0-or-later

import {Routes} from '@app/app/Routes';
import Channels from '@app/features/channel/state/Channels';
import type {GatewayHandlerContext} from '@app/features/gateway/events/EventRouter';
import GuildReadState from '@app/features/guild/state/GuildReadState';
import Messages from '@app/features/messaging/state/MessagingMessages';
import Navigation from '@app/features/navigation/state/Navigation';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import ReadStates from '@app/features/read_state/state/ReadStates';
import QuickSwitcher from '@app/features/search/state/QuickSwitcher';
import ChannelThreads, {type ThreadDeletePayload} from '@app/features/threads/state/ChannelThreads';
import ThreadGuilds from '@app/features/threads/state/ThreadGuilds';

export function handleThreadDelete(data: ThreadDeletePayload, _context: GatewayHandlerContext): void {
	if (!ThreadGuilds.isActive(data.guild_id)) return;
	const panelOpen = Navigation.threadId === data.id && Navigation.guildId != null && Navigation.channelId != null;
	ChannelThreads.handleThreadDelete(data);
	Messages.handleCleanup();
	const parent = data.parent_id ? Channels.getChannel(data.parent_id) : undefined;
	if (parent?.isThreadOnly() && ReadStates.lastMessageId(parent.id) === data.id) {
		let latest = parent.lastMessageId;
		if (latest === data.id) {
			latest = ChannelThreads.getThreadIdsForParent(parent.id).at(-1) ?? null;
			Channels.handleChannelCreate({channel: parent.withUpdates({last_message_id: latest})});
		}
		ReadStates.handleForumPostDiscarded(parent.id, latest);
		GuildReadState.handleGenericUpdate(parent.id);
	}
	if (panelOpen && Navigation.guildId && Navigation.channelId) {
		RouterUtils.replaceWith(Routes.guildChannel(Navigation.guildId, Navigation.channelId));
	}
	QuickSwitcher.recomputeIfOpen();
}
