// SPDX-License-Identifier: AGPL-3.0-or-later
// Чат окна аккаунта вне маршрута Fluxer (Ш5.4г): соседний чат (г3, Р183) и чат в отдельном окне (г4,
// Р185) — тот же вид канала Fluxer по своему каналу. Режим вида: `main` — чат в фокусе, `side` —
// соседний не в фокусе, `popout` — в отдельном окне. Ленту такого чата окно грузит само: Fluxer грузит
// сообщения только канала адреса.

import {DMChannelView} from '@app/features/channel/components/channel_view/DMChannelView';
import {GuildChannelView} from '@app/features/channel/components/channel_view/GuildChannelView';
import Channels from '@app/features/channel/state/Channels';
import {ChannelMessages} from '@app/features/messaging/state/ChannelMessages';
import Messages from '@app/features/messaging/state/MessagingMessages';
import {ME} from '@fluxer/constants/src/AppConstants';
import {observer} from 'mobx-react-lite';

export type ChatPaneMode = 'main' | 'side' | 'popout';

/** Лента чата не по адресу окна: догрузить, если пусто. */
export function ensureChatLoaded(channelId: string): void {
	const messages = ChannelMessages.get(channelId);
	if (messages !== undefined && (messages.length > 0 || messages.ready)) return;
	const channel = Channels.getChannel(channelId);
	if (channel === undefined) return;
	Messages.handleChannelSelect({guildId: channel.guildId ?? (channel.isPrivate() ? ME : undefined), channelId});
}

interface ChatViewProps {
	readonly channelId: string;
	readonly pane: ChatPaneMode;
	/** Сообщение, к которому перейти, — только у чата в фокусе. */
	readonly messageId?: string;
	/** Участникам хватает ширины чата (Р184). */
	readonly membersFit: boolean;
}

export const ChatView = observer(({channelId, pane, messageId, membersFit}: ChatViewProps) => {
	const channel = Channels.getChannel(channelId);
	if (channel === undefined) return null;
	if (channel.isPrivate()) {
		return (
			<DMChannelView
				channelId={channelId}
				pane={pane}
				membersFit={membersFit}
				data-flx="kitsulan.chat-view.dm-channel-view"
			/>
		);
	}
	return (
		<GuildChannelView
			channelId={channelId}
			guildId={channel.guildId}
			messageId={pane === 'main' ? messageId : undefined}
			pane={pane}
			membersFit={membersFit}
			data-flx="kitsulan.chat-view.guild-channel-view"
		/>
	);
});
