// SPDX-License-Identifier: AGPL-3.0-or-later
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {NotificationPreview as Level} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {Message} from '@fluxer/schema/src/domains/message/MessageResponseSchemas';
import {browserNotification} from './BrowserNotification';
import {NOTIFICATION_NSFW} from './NotificationFlags';

// Read consent from the receiving session, including accounts running in the background.
// Never fall back to another account's preference or to the original message on failure.
export async function messageNotification(
	base: string | undefined,
	token: string | null,
	message: Message,
	sender: string,
	gated: boolean,
	language: string,
) {
	const generic = browserNotification('{"kitsulan":1}', language)!;
	if (!base || !token || gated || message.content.includes('||')) return generic;
	try {
		const api = createKitsulanApi(base, () => token, (url, opts) =>
			fetch(url, {...opts, redirect: 'error', credentials: 'omit', referrerPolicy: 'no-referrer'}),
		);
		const {level} = await api.identity.getWebPush({}, {timeoutMs: 2000});
		if (level !== Level.SENDER && level !== Level.TEXT) return generic;
		const text = level === Level.TEXT && typeof message.flags === 'number' &&
			!(message.flags & NOTIFICATION_NSFW) && !message.message_snapshots?.length &&
			!message.attachments?.length && !message.stickers?.length && !message.embeds?.length;
		return browserNotification(JSON.stringify({
			kitsulan: 1,
			author: sender,
			sender_only: !text || !message.content,
			body: text ? Array.from(message.content).slice(0, 120).join('') : undefined,
		}), language) ?? generic;
	} catch {
		return generic;
	}
}
