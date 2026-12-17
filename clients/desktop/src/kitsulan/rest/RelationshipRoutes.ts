// SPDX-License-Identifier: AGPL-3.0-or-later
import Relationships from '@app/features/relationship/state/Relationships';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {mutate} from '@app/kitsulan/rest/Mutations';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {RelationshipTypes} from '@fluxer/constants/src/UserConstants';
import {
	type ChangeFriendshipRequest,
	SetBlockedRequestSchema,
	SetBlockedResponseSchema,
} from '@kitsulan/proto/kitsulan/relationship/v1/relationship_pb';

/**
 * Офлайн-действие по времени (Р23): время — сейчас по часам устройства. Fluxer узнаёт итог событием
 * `BlockUpdated` (`RELATIONSHIP_ADD` / `RELATIONSHIP_REMOVE`) на все свои устройства.
 */
async function setBlocked(request: BridgeRequest, blocked: boolean): Promise<undefined> {
	const userId = snowflake(request.params.user_id);
	await mutate(
		request,
		'setBlocked',
		SetBlockedRequestSchema,
		{userId, blocked, issuedAtMs: BigInt(Date.now())},
		SetBlockedResponseSchema,
	);
	return undefined;
}

function unavailable(request: BridgeRequest) {
	return fluxerError(request.method, request.path, 404, APIErrorCodes.NO_USERS_WITH_FLUXERTAG_EXIST, 'Заявка недоступна');
}

async function change(request: BridgeRequest, action: ChangeFriendshipRequest['action'], username?: string) {
	const target: ChangeFriendshipRequest['target'] = username === undefined
		? {case: 'userId', value: snowflake(request.params.user_id)}
		: {case: 'username', value: username};
	try {
		await request.api.relationship.changeFriendship(
			{target, action},
			{signal: request.signal, headers: {'Idempotency-Key': crypto.randomUUID()}},
		);
	} catch (error) {
		if (error instanceof ConnectError && error.code === Code.NotFound) throw unavailable(request);
		throw error;
	}
	return undefined;
}

const byId = '/users/@me/relationships/:user_id';
export const RELATIONSHIP_ROUTES: ReadonlyArray<Route> = [
	route('POST', '/users/@me/relationships', (request) => {
		const {username, discriminator} = request.body as {username: string; discriminator: string};
		if (!username || discriminator !== '0000') throw unavailable(request);
		return change(request, {case: 'request', value: true}, username);
	}),
	route('POST', byId, (request) => change(request, {case: 'request', value: true})),
	route('PUT', byId, (request) => {
		const type = (request.body as {type?: unknown} | null)?.type;
		if (type === RelationshipTypes.BLOCKED) return setBlocked(request, true);
		if (type !== undefined) throw unavailable(request);
		return change(request, {case: 'accept', value: true});
	}),
	route('PATCH', byId, (request) => {
		const body = request.body as {nickname?: string | null; share_voice_activity?: boolean | null};
		if (body.share_voice_activity === null) return change(request, {case: 'inheritVoiceActivity', value: true});
		if (typeof body.share_voice_activity === 'boolean') {
			return change(request, {case: 'shareVoiceActivity', value: body.share_voice_activity});
		}
		if (body.nickname === undefined) throw unavailable(request);
		return change(request, {case: 'nickname', value: body.nickname ?? ''});
	}),
	route('DELETE', byId, (request) =>
		Relationships.isBlocked(request.params.user_id)
			? setBlocked(request, false)
			: change(request, {case: 'remove', value: true}),
	),
];
