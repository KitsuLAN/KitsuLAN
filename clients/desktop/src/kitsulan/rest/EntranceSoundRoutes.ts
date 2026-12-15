// SPDX-License-Identifier: AGPL-3.0-or-later

import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {type Route, route} from '@app/kitsulan/rest/RestBridge';
import type {EntranceSound} from '@kitsulan/proto/kitsulan/voice/v1/voice_pb';

function entry(sound: EntranceSound) {
	return {
		id: id(sound.id),
		name: sound.name,
		hash: sound.hash,
		extension: 'wav',
		content_type: 'audio/wav',
		duration_ms: sound.durationMs,
		size_bytes: sound.sizeBytes,
		url: `/users/@me/entrance-audio/${id(sound.id)}`,
		created_at: isoFromMs(sound.createdAtMs),
	};
}

export const ENTRANCE_SOUND_ROUTES: ReadonlyArray<Route> = [
	route('GET', '/users/@me/entrance-sounds', async ({api, signal}) => {
		const {sounds, selections} = await api.voice.listEntranceSounds({}, {signal});
		return {
			sounds: sounds.map(entry),
			selections: selections.map((s) => ({scope_id: s.scopeId, sound_id: id(s.soundId)})),
		};
	}),
	route('POST', '/users/@me/entrance-sounds', async ({api, signal, body}) => {
		const {name, audio} = body as {name: string; audio: string};
		const wav = Uint8Array.from(atob(audio), (ch) => ch.charCodeAt(0));
		const result = await api.voice.uploadEntranceSound({name, wav}, {signal});
		if (!result.sound) throw new Error('Missing uploaded entrance sound');
		return entry(result.sound);
	}),
	route('PATCH', '/users/@me/entrance-sounds/:sound_id', async ({api, signal, body, params}) => {
		const {name} = body as {name: string};
		const result = await api.voice.renameEntranceSound({soundId: snowflake(params.sound_id), name}, {signal});
		if (!result.sound) throw new Error('Missing renamed entrance sound');
		return entry(result.sound);
	}),
	route('DELETE', '/users/@me/entrance-sounds/:sound_id', async ({api, signal, params}) => {
		await api.voice.deleteEntranceSound({soundId: snowflake(params.sound_id)}, {signal});
	}),
	route('PUT', '/users/@me/entrance-sound-selections', async ({api, signal, body}) => {
		const {scope_id, sound_id} = body as {scope_id: string; sound_id: string | null};
		await api.voice.selectEntranceSound({scopeId: scope_id, soundId: sound_id === null ? 0n : snowflake(sound_id)}, {signal});
	}),
	route('GET', '/users/@me/entrance-audio/:sound_id', async ({api, signal, params, query}) => {
		const {wav} = await api.voice.getEntranceAudio(
			{soundId: snowflake(params.sound_id), ticket: query.get('ticket') ?? ''},
			{signal},
		);
		return wav;
	}),
];
