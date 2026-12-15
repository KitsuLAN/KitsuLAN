// SPDX-License-Identifier: AGPL-3.0-or-later

import {knownChannel} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, requireGateway, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {type BroadcastAction, StageAction} from '@kitsulan/proto/kitsulan/voice/v1/voice_pb';

async function update(request: BridgeRequest, action: StageAction, userId = 0n) {
	const body = (request.body ?? {}) as Record<string, unknown>;
	const channelId = snowflake(request.params.channel_id ?? body.channel_id);
	const {channel} = knownChannel(request, requireGateway(request), channelId);
	const guildId = channel.guildId;
	const result = await request.api.voice.updateStage({
		channelId, guildId, action, userId,
		topic: typeof body.topic === 'string' ? body.topic : '',
		disconnectAll: request.query.get('disconnect_all') === 'true',
	}, {signal: request.signal});
	return {id: result.stageId.toString(), guild_id: guildId.toString(), channel_id: channelId.toString(), topic: result.topic, privacy_level: 2};
}

export const STAGE_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/channels/:channel_id/broadcast', async (request) => {
		const channelId = snowflake(request.params.channel_id);
		const {channel} = knownChannel(request, requireGateway(request), channelId);
		const body = request.body as {action: BroadcastAction; event: string; text?: string; target?: string; message?: string; revision: string};
		return request.api.voice.broadcast({
			guildId: channel.guildId, channelId, action: body.action, text: body.text ?? '',
			broadcastId: snowflake(body.event), revision: snowflake(body.revision),
			userId: snowflake(body.target ?? '0'), messageId: snowflake(body.message ?? '0'),
		}, {signal: request.signal});
	}),
	route('POST', '/stage-instances', (request) => update(request, StageAction.START)),
	route('PATCH', '/stage-instances/:channel_id', (request) => update(request, StageAction.EDIT)),
	route('DELETE', '/stage-instances/:channel_id', (request) => update(request, StageAction.END)),
	route('PATCH', '/guilds/:guild_id/voice-states/:user_id', async (request) => {
		const body = request.body as Record<string, unknown>;
		const self = request.params.user_id === '@me';
		let action: StageAction;
		if (body.suppress === true) action = StageAction.AUDIENCE;
		else if (body.suppress === false) action = self ? StageAction.PROMOTE_SELF : StageAction.INVITE;
		else if (body.accept_invite === true) action = StageAction.ACCEPT;
		else action = body.request_to_speak_timestamp ? StageAction.RAISE : StageAction.LOWER;
		await update(request, action, self ? 0n : snowflake(request.params.user_id));
	}),
];
