// SPDX-License-Identifier: AGPL-3.0-or-later

import Accessibility from '@app/features/accessibility/state/Accessibility';
import styles from '@app/features/channel/components/NewMessageAnnouncer.module.css';
import type {Channel} from '@app/features/channel/models/Channel';
import GuildMatureContentAgree from '@app/features/guild/state/GuildMatureContentAgree';
import {HIDDEN_SPOILER_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {NOTIFICATION_NSFW} from '@app/kitsulan/push/NotificationFlags';
import MessagesState from '@app/features/messaging/state/MessagingMessages';
import {buildMessageNotificationBody} from '@app/features/notification/utils/MessageNotificationPreview';
import Users from '@app/features/user/state/Users';
import * as NicknameUtils from '@app/features/user/utils/NicknameUtils';
import {compare as compareSnowflakes} from '@fluxer/snowflake/src/SnowflakeUtils';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useRef, useState} from 'react';

const NEW_MESSAGE_DESCRIPTOR = msg({
	message: '{authorName}: {messageText}',
	comment:
		'Screen reader announcement for one new message in the open channel. authorName is who sent it, messageText is a short preview of the message.',
});
const NEW_MESSAGES_DESCRIPTOR = msg({
	message: '{count, plural, one {# new message} other {# new messages}}, latest from {authorName}: {messageText}',
	comment:
		'Screen reader announcement when several new messages arrive in the open channel at once. count is how many, authorName and messageText describe the newest one.',
});

const ANNOUNCE_INTERVAL_MS = 1500;

interface NewMessageAnnouncerProps {
	channel: Channel;
	following: boolean;
}

export const NewMessageAnnouncer = observer(({channel, following}: NewMessageAnnouncerProps) => {
	const {i18n} = useLingui();
	const enabled = Accessibility.screenReaderAnnounceNewMessages && following;
	const messages = MessagesState.getMessages(channel.id);
	const ready = messages.ready;
	const newest = ready ? messages.last() : undefined;
	const newestId = newest?.id ?? null;
	const lastSeenIdRef = useRef<string | null | undefined>(undefined);
	const pendingRef = useRef(new Set<string>());
	const timerRef = useRef<number | null>(null);
	const [announcement, setAnnouncement] = useState('');
	useEffect(() => {
		const previousId = lastSeenIdRef.current;
		lastSeenIdRef.current = enabled && ready ? newestId : undefined;
		if (!enabled || previousId === undefined || newestId == null) return;
		if (previousId !== null && compareSnowflakes(newestId, previousId) <= 0) return;
		for (const message of messages.toArray()) {
			if (previousId !== null && compareSnowflakes(message.id, previousId) <= 0) continue;
			if (message.author.id === Users.currentUserId || message.blocked) continue;
			pendingRef.current.add(message.id);
		}
		if (pendingRef.current.size === 0 || timerRef.current != null) return;
		setAnnouncement('');
		timerRef.current = window.setTimeout(() => {
			timerRef.current = null;
			const ids = pendingRef.current;
			const pending = MessagesState.getMessages(channel.id).toArray().filter(
				(message) => ids.has(message.id) && !message.blocked && message.author.id !== Users.currentUserId,
			);
			ids.clear();
			const latest = pending[pending.length - 1];
			if (!latest) return;
			const authorName = NicknameUtils.getNickname(latest.author, channel.guildId, channel.id);
			const hidden = (latest.flags & NOTIFICATION_NSFW) !== 0 || latest.messageSnapshots?.length ||
				latest.content.includes('||') ||
				GuildMatureContentAgree.isGatedContent({channelId: channel.id, guildId: channel.guildId ?? null});
			const messageText = hidden ? i18n._(HIDDEN_SPOILER_DESCRIPTOR) : buildMessageNotificationBody(latest, i18n, true);
			setAnnouncement(
				pending.length === 1
					? i18n._(NEW_MESSAGE_DESCRIPTOR, {authorName, messageText})
					: i18n._(NEW_MESSAGES_DESCRIPTOR, {count: pending.length, authorName, messageText}),
			);
		}, ANNOUNCE_INTERVAL_MS);
	}, [newestId, ready, enabled, messages, channel, i18n]);
	useEffect(() => {
		if (!enabled || !ready) setAnnouncement('');
		return () => {
			if (timerRef.current != null) window.clearTimeout(timerRef.current);
			timerRef.current = null;
			pendingRef.current.clear();
		};
	}, [enabled, ready]);
	return (
		<span className={styles.srOnly} aria-live="polite" aria-atomic={true} data-flx="channel.new-message-announcer">
			{enabled ? announcement : ''}
		</span>
	);
});
