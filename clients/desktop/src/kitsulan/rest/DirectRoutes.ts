// SPDX-License-Identifier: AGPL-3.0-or-later
// Личные каналы: открыть — REST Fluxer → `DirectService.OpenDirectChannel` (шаг 5.2b).

import {directChannel} from '@app/kitsulan/gateway/translate/Guild';
import {unknownUser, userCard} from '@app/kitsulan/gateway/translate/User';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';

/** Собеседник: `recipient_id` или единственный в `recipients`. Групповых личных каналов нет (Р25). */
function peerId(request: BridgeRequest): bigint {
	const body = (request.body ?? {}) as {recipient_id?: unknown; recipients?: unknown};
	if (Array.isArray(body.recipients) && body.recipients.length !== 1) {
		const code = APIErrorCodes.NOT_IMPLEMENTED;
		throw fluxerError(request.method, request.path, 501, code, 'Личный канал — только на двоих');
	}
	return snowflake(body.recipient_id ?? (Array.isArray(body.recipients) ? body.recipients[0] : undefined));
}

/**
 * Нет общей гильдии и нет такого пользователя для ядра неразличимы (Р50): Fluxer покажет
 * «написать этому пользователю нельзя».
 */
function unreachable(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof ConnectError) || error.code !== Code.NotFound) return error;
	const code = APIErrorCodes.CANNOT_SEND_MESSAGES_TO_USER;
	return fluxerError(request.method, request.path, 403, code, 'Написать этому пользователю нельзя');
}

async function setPin(request: BridgeRequest, pinned: boolean): Promise<void> {
	await request.api.direct.setDirectPin(
		{channelId: snowflake(request.params.channel_id), pinned},
		{signal: request.signal},
	);
}

export const DIRECT_ROUTES: ReadonlyArray<Route> = [
	route('PUT', '/users/@me/channels/:channel_id/pin', (request) => setPin(request, true)),
	route('DELETE', '/users/@me/channels/:channel_id/pin', (request) => setPin(request, false)),
	route('POST', '/users/@me/channels', async (request) => {
		const userId = peerId(request);
		const response = await request.api.direct
			.openDirectChannel({userId}, {signal: request.signal})
			.catch((error: unknown) => {
				throw unreachable(request, error);
			});
		const channel = response.channel;
		if (channel === undefined) {
			const code = APIErrorCodes.INTERNAL_SERVER_ERROR;
			throw fluxerError(request.method, request.path, 502, code, 'Ядро не вернуло канал');
		}
		request.gateway?.directChannelOpened(channel, response.peer);
		const peer = response.peer !== undefined ? userCard(response.peer) : unknownUser(channel.peerId);
		return directChannel(channel, peer, response.state);
	}),
];
