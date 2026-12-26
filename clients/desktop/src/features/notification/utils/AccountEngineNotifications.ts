// SPDX-License-Identifier: AGPL-3.0-or-later

import {messageNotification} from '@app/kitsulan/push/MessageNotification';
import i18n from '@app/app/I18n';
import {Routes} from '@app/app/Routes';
import AccountEngine from '@app/features/account_engine/state/AccountEngine';
import {
	type AccountNotificationPreferences,
	accountSoundEnabled,
	shouldShowAccountNotification,
} from '@app/features/notification/utils/AccountNotificationGate';
import {clearChannelNotifications, trackNotification} from '@app/features/notification/utils/NotificationTracker';
import * as NotificationUtils from '@app/features/notification/utils/NotificationUtils';
import {SoundType} from '@app/features/notification/utils/SoundUtils';
import {AppStorageKey} from '@app/features/platform/state/AppStorageKeys';
import SessionManager, {type Account} from '@app/features/platform/state/AuthSession';
import {getPersistentStorageBackend} from '@app/features/platform/state/PersistentStorageBackend';
import {Logger} from '@app/features/platform/utils/AppLogger';
import StreamerMode from '@app/features/streamer_mode/state/StreamerMode';
import {formatNicknameForStreamerMode} from '@app/features/user/utils/NicknameUtils';
import {MessageTypes} from '@fluxer/constants/src/ChannelConstants';
import type {AccountEngineNotification} from '@fluxer/desktop_ipc/src/AccountEngineContract';
import type {Message as WireMessage} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import {LRUCache} from 'lru-cache';

const SYNCED_PREFERENCES_LOCAL_KEY = 'UserSettings:syncedPreferencesLocal';

const logger = new Logger('AccountEngineNotifications');
const notifiedMessages = new LRUCache<string, true>({max: 500});

function parseNotificationsEnabled(value: string): boolean {
	try {
		const parsed: unknown = JSON.parse(value);
		return (
			typeof parsed === 'object' &&
			parsed !== null &&
			(parsed as {browserNotificationsEnabled?: unknown}).browserNotificationsEnabled === true
		);
	} catch {
		return false;
	}
}

interface StoredAccountNotificationPreferences {
	readonly notification: string | null;
	readonly syncedPreferences: string | null;
}

const PREFERENCES_CACHE_TTL_MS = 5_000;
const storedPreferences = new LRUCache<string, Promise<StoredAccountNotificationPreferences>>({
	max: 256,
	ttl: PREFERENCES_CACHE_TTL_MS,
});

function readStoredPreferences(accountKey: string): Promise<StoredAccountNotificationPreferences> {
	const cached = storedPreferences.get(accountKey);
	if (cached !== undefined) return cached;
	const backend = getPersistentStorageBackend();
	const read = Promise.all([
		backend.get(accountKey, AppStorageKey.NOTIFICATION),
		backend.get(accountKey, SYNCED_PREFERENCES_LOCAL_KEY),
	]).then(([notification, syncedPreferences]) => ({
		notification: notification?.value ?? null,
		syncedPreferences: syncedPreferences?.value ?? null,
	}));
	storedPreferences.set(accountKey, read);
	read.catch(() => storedPreferences.delete(accountKey));
	return read;
}

async function readAccountNotificationPreferences(
	accountKey: string,
	soundType: SoundType,
): Promise<AccountNotificationPreferences> {
	const stored = await readStoredPreferences(accountKey);
	return {
		notificationsEnabled: stored.notification === null ? false : parseNotificationsEnabled(stored.notification),
		soundEnabled: accountSoundEnabled(stored.syncedPreferences, soundType),
	};
}

function parseWireMessage(value: unknown): WireMessage | null {
	if (typeof value !== 'object' || value === null) return null;
	const message = value as Partial<WireMessage>;
	const author = message.author as Partial<WireMessage['author']> | undefined;
	if (typeof message.id !== 'string' || typeof message.channel_id !== 'string') return null;
	if (typeof author !== 'object' || author === null) return null;
	if (typeof author.id !== 'string' || typeof author.username !== 'string') return null;
	return {
		...message,
		content: typeof message.content === 'string' ? message.content : '',
		mentions: Array.isArray(message.mentions) ? message.mentions : [],
		attachments: Array.isArray(message.attachments) ? message.attachments : [],
		embeds: Array.isArray(message.embeds) ? message.embeds : [],
		stickers: Array.isArray(message.stickers) ? message.stickers : [],
	} as WireMessage;
}

function gate(
	accountKey: string,
	notificationKey: string,
	preferences: AccountNotificationPreferences | null,
): Account | null {
	const account = SessionManager.getAccount(accountKey);
	const allowed = shouldShowAccountNotification({
		accountKey,
		currentAccountKey: SessionManager.currentAccountKey,
		account,
		streamerModeBlocksNotifications: StreamerMode.shouldDisableNotifications,
		alreadyNotified: notifiedMessages.has(notificationKey),
		preferences,
		now: Date.now(),
	});
	return allowed ? account : null;
}

async function showAccountEngineNotification(notification: AccountEngineNotification): Promise<void> {
	const {accountKey} = notification;
	const message = parseWireMessage(notification.message);
	if (message === null) return;
	const notificationKey = `${accountKey}:${message.id}`;
	if (gate(accountKey, notificationKey, null) === null) return;
	const guildId = message.guild_id ?? null;
	const soundType = guildId === null ? SoundType.DirectMessage : SoundType.Message;
	const preferences = await readAccountNotificationPreferences(accountKey, soundType);
	const account = gate(accountKey, notificationKey, preferences);
	if (account === null) return;
	notifiedMessages.set(notificationKey, true);
	if (preferences.soundEnabled && message.type !== MessageTypes.CALL) {
		if (guildId === null) {
			NotificationUtils.playDirectMessageNotificationSoundIfEnabled();
		} else {
			NotificationUtils.playNotificationSoundIfEnabled();
		}
	}
	const {title, body} = await messageNotification(
		account.instance?.apiEndpoint, account.token, message,
		formatNicknameForStreamerMode(message.member?.nick || message.author.global_name || message.author.username),
		notification.gated, i18n.locale,
	);
	if (SessionManager.getAccount(accountKey)?.token !== account.token || accountKey === SessionManager.currentAccountKey) return;
	try {
		const result = await NotificationUtils.showNotification({
			id: notificationKey,
			title,
			body,
			url:
				guildId === null
					? Routes.dmChannelMessage(message.channel_id, message.id)
					: Routes.channelMessage(guildId, message.channel_id, message.id),
			playSound: false,
			accountKey,
		});
		trackNotification(accountKey, message.channel_id, {
			browserNotification: result.browserNotification,
			nativeId: result.nativeNotificationId,
		});
	} catch (error) {
		logger.error('Failed to show a notification for another account', {accountKey, messageId: message.id}, error);
	}
}

let stopListening: (() => void) | null = null;

export function startAccountEngineNotifications(): () => void {
	if (stopListening !== null) return stopListening;
	const disposeNotification = AccountEngine.onNotification((notification) => {
		void showAccountEngineNotification(notification);
	});
	const disposeChannelRead = AccountEngine.onChannelRead((accountKey, channelId) => {
		clearChannelNotifications(accountKey, channelId);
	});
	stopListening = () => {
		disposeNotification();
		disposeChannelRead();
		stopListening = null;
	};
	return stopListening;
}
