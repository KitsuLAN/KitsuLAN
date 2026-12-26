// SPDX-License-Identifier: AGPL-3.0-or-later

import {LexicalChannelTextareaContent} from '@app/features/channel/components/LexicalChannelTextareaContent';
import type {Channel} from '@app/features/channel/models/Channel';
import GuildMembers from '@app/features/member/state/GuildMembers';
import Drafts from '@app/features/messaging/state/MessagingDrafts';
import Permission from '@app/features/permissions/state/Permission';
import Users from '@app/features/user/state/Users';
import {mailText} from '@app/kitsulan/auth/Email';
import {bridgeGateway} from '@app/kitsulan/rest';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {observer} from 'mobx-react-lite';

interface ChannelTextareaProps {
	readonly channel: Channel;
	readonly inputSuppressed?: boolean;
	readonly placeholder?: string;
}

export const ChannelTextarea = observer(({channel, inputSuppressed = false, placeholder}: ChannelTextareaProps) => {
	const accountKey = Users.viewAccountKey;
	const draft = Drafts.getDraft(channel.id);
	const draftSegments = Drafts.getDraftSegments(channel.id);
	const peer = channel.getRecipientId();
	const botReadOnly = Boolean(
		peer && Users.getUser(peer)?.bot && bridgeGateway()?.translateContext().directChannel(BigInt(channel.id))?.canSend === false,
	);
	let disabled = botReadOnly;
	if (!channel.isPrivate()) {
		disabled =
			!Permission.can(Permissions.SEND_MESSAGES, channel) ||
			GuildMembers.isUserTimedOut(
				channel.guildId == null ? null : channel.guildId,
				Users.currentUser == null ? null : Users.currentUser.id,
			);
	}
	return (
		<LexicalChannelTextareaContent
			key={`${accountKey ?? ''}:${channel.id}`}
			accountKey={accountKey}
			channel={channel}
			draft={draft}
			draftSegments={draftSegments}
			disabled={disabled}
			inputSuppressed={inputSuppressed}
			placeholder={
				botReadOnly
					? mailText('Переписка с ботом недоступна. История сохранена.', 'You can still read this chat, but you can’t message this bot.')
					: placeholder
			}
			data-flx="channel.channel-textarea.lexical-channel-textarea-content"
		/>
	);
});
