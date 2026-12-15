// SPDX-License-Identifier: AGPL-3.0-or-later
// Звонки в личных каналах (Р283): `DirectCall` ядра → события звонка Fluxer. Fluxer отличает начало
// звонка (`CALL_CREATE`) от изменения (`CALL_UPDATE`), а ядро шлёт звонок целиком, поэтому переводчик
// помнит, какие звонки клиенту уже сказаны. Новая сессия (`Synced`) говорит все заново, а звонки,
// кончившиеся без связи, — `CALL_DELETE`: сервер Fluxer шлёт после READY только идущие.

import {type Dispatch, dispatch} from '@app/kitsulan/gateway/translate/Dispatch';
import {voiceState} from '@app/kitsulan/gateway/translate/Guild';
import {id} from '@app/kitsulan/rest/Convert';
import type {GatewayCallData} from '@app/features/voice/state/CallStateMachine';
import {AUTOMATIC_VOICE_REGION_ID} from '@fluxer/constants/src/ChannelConstants';
import type {DirectCall} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';

/** Звонок ядра — данные звонка Fluxer. При сбросе региона явно обновляем выбор у обоих участников. */
export function callData(call: DirectCall): GatewayCallData {
	return {
		channel_id: id(call.channelId),
		region: call.voiceNode ? id(call.voiceNode) : AUTOMATIC_VOICE_REGION_ID,
		...(call.messageId !== 0n && {message_id: id(call.messageId)}),
		ringing: call.ringing.map(id),
		voice_states: call.voiceStates.map(voiceState),
	};
}

export class CallTranslator {
	private readonly known = new Set<bigint>();

	/** `Synced`: идущие звонки — начало, кончившиеся без связи — конец. */
	synced(calls: ReadonlyArray<DirectCall>): Array<Dispatch> {
		const current = new Set(calls.map((call) => call.channelId));
		const ended = [...this.known].filter((channelId) => !current.has(channelId)).map((channelId) => this.ended(channelId));
		this.known.clear();
		return [...ended, ...calls.map((call) => this.updated(call))];
	}

	/** `DirectCallUpdated`: первый раз — начало звонка, дальше — изменение. */
	updated(call: DirectCall): Dispatch {
		const known = this.known.has(call.channelId);
		this.known.add(call.channelId);
		return known ? dispatch('CALL_UPDATE', callData(call)) : dispatch('CALL_CREATE', callData(call));
	}

	/** `DirectCallEnded`. */
	ended(channelId: bigint): Dispatch {
		this.known.delete(channelId);
		return dispatch('CALL_DELETE', {channel_id: id(channelId)});
	}
}
