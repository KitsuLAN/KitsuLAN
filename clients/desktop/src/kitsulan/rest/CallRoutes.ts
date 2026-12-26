// SPDX-License-Identifier: AGPL-3.0-or-later
// Звонки в личных каналах (Р283): REST звонка Fluxer → `DirectService` ядра. Вход в голос звонка — не
// здесь, а op 4 шлюза с каналом без гильдии; звонок и вызов приходят событиями `CALL_*`.

import {currentVoiceNodes} from '@app/kitsulan/instance/InstanceVoice';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {nodeLatencies} from '@app/kitsulan/voice/NodeLatency';
import {AUTOMATIC_VOICE_REGION_ID} from '@fluxer/constants/src/ChannelConstants';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, requireGateway, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';

const channelIdOf = (request: BridgeRequest): bigint => snowflake(request.params.channel_id);

/** Адресаты вызова или отмены. Пустой выбор при старте обрабатывается без запроса. */
function recipientsOf(request: BridgeRequest): Array<bigint> | undefined {
	const recipients = ((request.body ?? {}) as {recipients?: unknown}).recipients;
	if (recipients === undefined) return undefined;
	if (!Array.isArray(recipients) || recipients.some((id) => typeof id !== 'string' || snowflake(id) <= 0n)) {
		throw invalidField(request, 'recipients');
	}
	return recipients.map((id) => snowflake(id));
}

export const CALL_ROUTES: ReadonlyArray<Route> = [
	// Право на звонок независимо от права писать. Тихий режим знает только получатель.
	route('GET', '/channels/:channel_id/call', async (request) => {
		const context = requireGateway(request).translateContext();
		const id = channelIdOf(request);
		if (!context.directChannel(id) && !context.directGroup?.(id)) {
			const code = APIErrorCodes.UNKNOWN_CHANNEL;
			throw fluxerError(request.method, request.path, 404, code, 'Звонить можно только в личном канале');
		}
		const {ringable} = await request.api.direct.checkDirectCall(
			{channelId: channelIdOf(request)},
			{signal: request.signal},
		);
		return {ringable};
	}),

	route('PATCH', '/channels/:channel_id/call', async (request) => {
		const region = (request.body as {region?: unknown} | undefined)?.region;
		const automatic = region === AUTOMATIC_VOICE_REGION_ID;
		const voiceNode = automatic ? 0n : snowflake(region);
		if (!automatic && (typeof region !== 'string' || voiceNode <= 0n || voiceNode > 0x7fffffffffffffffn)) {
			throw invalidField(request, 'region');
		}
		const latencies = automatic ? await nodeLatencies(currentVoiceNodes()) : [];
		await request.api.direct.setDirectCallRegion(
			{channelId: channelIdOf(request), voiceNode, nodeLatencies: latencies},
			{signal: request.signal},
		);
		return undefined;
	}),

	route('POST', '/channels/:channel_id/call/ring', async (request) => {
		const userIds = recipientsOf(request);
		if (userIds?.length === 0) return undefined;
		await request.api.direct.ringDirectCall({channelId: channelIdOf(request), userIds}, {signal: request.signal});
		return undefined;
	}),

	/** Перестать звонить: себе — отказ, собеседнику — звонящий отменил вызов. */
	route('POST', '/channels/:channel_id/call/stop-ringing', async (request) => {
		await request.api.direct.stopDirectCallRinging(
			{channelId: channelIdOf(request), userIds: recipientsOf(request) ?? []},
			{signal: request.signal},
		);
		return undefined;
	}),
];
