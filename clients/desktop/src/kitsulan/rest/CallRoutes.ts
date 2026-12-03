// SPDX-License-Identifier: AGPL-3.0-or-later
// Звонки в личных каналах (Р283): REST звонка Fluxer → `DirectService` ядра. Вход в голос звонка — не
// здесь, а op 4 шлюза с каналом без гильдии; звонок и вызов приходят событиями `CALL_*`. Регион у
// личного звонка только «Автоматически» (Р341): меню смены спрятано (`Capabilities.callRegions`).

import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';

const channelIdOf = (request: BridgeRequest): bigint => snowflake(request.params.channel_id);

/** Кому перестать звонить: `recipients` Fluxer; нет — себе (как у сервера Fluxer). */
function recipientsOf(request: BridgeRequest): Array<bigint> {
	const recipients = ((request.body ?? {}) as {recipients?: unknown}).recipients;
	return Array.isArray(recipients) ? recipients.map((value) => snowflake(value)) : [];
}

export const CALL_ROUTES: ReadonlyArray<Route> = [
	/**
	 * Можно ли позвонить: тому, кому можно писать (Р285) — `can_send` личного канала. Беззвучных вызовов у
	 * KitsuLAN нет. Не личный канал — 404.
	 */
	route('GET', '/channels/:channel_id/call', async (request) => {
		const channel = requireGateway(request).translateContext().directChannel(channelIdOf(request));
		if (channel === undefined) {
			const code = APIErrorCodes.UNKNOWN_CHANNEL;
			throw fluxerError(request.method, request.path, 404, code, 'Звонить можно только в личном канале');
		}
		return {ringable: channel.canSend, silent: false};
	}),

	/** Позвонить собеседнику: ядро само выбирает, кому (личный канал — на двоих). */
	route('POST', '/channels/:channel_id/call/ring', async (request) => {
		await request.api.direct.ringDirectCall({channelId: channelIdOf(request)}, {signal: request.signal});
		return undefined;
	}),

	/** Перестать звонить: себе — отказ, собеседнику — звонящий отменил вызов. */
	route('POST', '/channels/:channel_id/call/stop-ringing', async (request) => {
		await request.api.direct.stopDirectCallRinging(
			{channelId: channelIdOf(request), userIds: recipientsOf(request)},
			{signal: request.signal},
		);
		return undefined;
	}),
];
