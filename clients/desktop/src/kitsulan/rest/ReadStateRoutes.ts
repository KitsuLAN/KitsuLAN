// SPDX-License-Identifier: AGPL-3.0-or-later
// Прочитанное: подтверждения Fluxer → `GatewayCore.ackRead` (шаг 5.2b). Ядро само сливает их по
// каналу и шлёт `AckRead`; ответ Fluxer получает сразу, другие устройства — `ReadStateUpdated`.

import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeGateway, type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';

interface AckEntry {
	readonly channelId: string;
	readonly messageId: string;
	readonly mentionCount: number;
	/** «Отметить непрочитанным»: прочитанное у ядра только растёт — остаётся на этом устройстве. */
	readonly manual: boolean;
}

function gatewayOf(request: BridgeRequest): BridgeGateway {
	if (request.gateway === null) {
		const code = APIErrorCodes.SERVICE_UNAVAILABLE;
		throw fluxerError(request.method, request.path, 503, code, 'Нет соединения с инстансом');
	}
	return request.gateway;
}

function entries(body: unknown): Array<AckEntry> {
	const list = (body as {read_states?: unknown} | null)?.read_states;
	if (!Array.isArray(list)) return [];
	const result: Array<AckEntry> = [];
	for (const item of list as Array<Record<string, unknown>>) {
		if (typeof item?.channel_id !== 'string' || typeof item.message_id !== 'string') continue;
		result.push({
			channelId: item.channel_id,
			messageId: item.message_id,
			mentionCount: typeof item.mention_count === 'number' ? item.mention_count : 0,
			manual: item.manual === true,
		});
	}
	return result;
}

/** Канал, которого сессия не знает, пропускается: подтверждать нечего. */
function ack(gateway: BridgeGateway, entry: AckEntry): void {
	if (entry.manual) return;
	const channelId = snowflake(entry.channelId);
	const guildId = gateway.guildOf(channelId);
	if (guildId !== undefined) gateway.ackRead(guildId, channelId, snowflake(entry.messageId));
}

export const READ_STATE_ROUTES: ReadonlyArray<Route> = [
	/** Ответ — прочитанное после подтверждения, как его применит сервер: упоминаний не осталось. */
	route('POST', '/read-states/ack', async (request) => {
		const gateway = gatewayOf(request);
		const list = entries(request.body);
		for (const entry of list) ack(gateway, entry);
		return {
			read_states: list.map((entry) => ({
				id: entry.channelId,
				mention_count: entry.manual ? entry.mentionCount : 0,
				last_message_id: entry.messageId,
				last_pin_timestamp: null,
			})),
		};
	}),

	route('POST', '/read-states/ack-bulk', async (request) => {
		const gateway = gatewayOf(request);
		for (const entry of entries(request.body)) ack(gateway, entry);
		return undefined;
	}),

	route('POST', '/channels/:channel_id/messages/:message_id/ack', async (request) => {
		const gateway = gatewayOf(request);
		const body = (request.body ?? {}) as Record<string, unknown>;
		ack(gateway, {
			channelId: request.params.channel_id,
			messageId: request.params.message_id,
			mentionCount: typeof body.mention_count === 'number' ? body.mention_count : 0,
			manual: body.manual === true,
		});
		return undefined;
	}),
];
