// SPDX-License-Identifier: AGPL-3.0-or-later

import type {FavoriteMemeWire} from '@app/features/expressions/models/FavoriteMeme';
import {knownMessage} from '@app/kitsulan/gateway/MessageWindow';
import {bytesOfHex, id, snowflake} from '@app/kitsulan/rest/Convert';
import {type Route, route} from '@app/kitsulan/rest/RestBridge';
import type {SavedMedia} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

function entry(item?: SavedMedia): FavoriteMemeWire {
	if (!item?.file) throw new Error('Missing saved media');
	const file = item.file;
	return {
		id: id(item.id),
		user_id: id(item.userId),
		name: item.name,
		alt_text: item.altText || null,
		tags: item.tags,
		attachment_id: id(item.id),
		filename: file.fileName,
		content_type: file.mimeType,
		content_hash: Array.from(file.blake3, (v) => v.toString(16).padStart(2, '0')).join(''),
		size: Number(file.sizeBytes),
		width: file.width || null,
		height: file.height || null,
		duration: null,
		is_gifv: false,
		hidden_preview: file.sensitive || file.spoiler,
		url: item.url,
		gif_slug: null,
		gif_provider: null,
		media: null,
		placeholder: file.thumbhash.length ? btoa(String.fromCharCode(...file.thumbhash)) : null,
	};
}

type Metadata = {name?: string; alt_text?: string | null; tags?: Array<string>};

export const SAVED_MEDIA_ROUTES: ReadonlyArray<Route> = [
	route('GET', '/users/@me/memes', async ({api, signal}) => {
		const {items} = await api.message.listSavedMedia({}, {signal});
		return items.map(entry);
	}),
	route('POST', '/channels/:channel_id/messages/:message_id/memes', async ({api, signal, params, body}) => {
		const data = body as Metadata & {attachment_id?: string; embed_index?: number};
		const messageId = snowflake(params.message_id);
		const index = Number(snowflake(data.attachment_id) - messageId);
		const hash = knownMessage(params.channel_id, params.message_id)?.attachments?.[index]?.content_hash;
		const {item} = await api.message.saveMedia({
			channelId: snowflake(params.channel_id),
			messageId,
			source: data.attachment_id
				? {case: 'attachmentIndex', value: index}
				: {case: 'embedIndex', value: data.embed_index ?? 0},
			expectedBlake3: hash ? bytesOfHex(hash) : undefined,
			name: data.name,
			altText: data.alt_text ?? '',
			tags: data.tags,
		}, {signal});
		return entry(item);
	}),
	route('PATCH', '/users/@me/memes/:meme_id', async ({api, signal, params, body}) => {
		const data = body as Metadata;
		const {item} = await api.message.editSavedMedia({
			id: snowflake(params.meme_id),
			name: data.name,
			altText: data.alt_text === null ? '' : data.alt_text,
			tags: data.tags,
			replaceTags: data.tags !== undefined,
		}, {signal});
		return entry(item);
	}),
	route('DELETE', '/users/@me/memes/:meme_id', async ({api, signal, params}) => {
		await api.message.deleteSavedMedia({id: snowflake(params.meme_id)}, {signal});
	}),
];
