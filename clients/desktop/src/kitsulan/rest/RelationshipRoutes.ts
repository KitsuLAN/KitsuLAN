// SPDX-License-Identifier: AGPL-3.0-or-later
// Отношения: из них у KitsuLAN только блокировка (Р25) — REST Fluxer → мутация `SetBlocked` через шлюз
// (Ш5.3г). Друзей нет, их входы спрятаны (`Capabilities.friends`).

import {snowflake} from '@app/kitsulan/rest/Convert';
import {mutate} from '@app/kitsulan/rest/Mutations';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {RelationshipTypes} from '@fluxer/constants/src/UserConstants';
import {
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

export const RELATIONSHIP_ROUTES: ReadonlyArray<Route> = [
	/** Заблокировать (`type: 2`). Без типа это «принять заявку» — друзей у KitsuLAN нет. */
	route('PUT', '/users/@me/relationships/:user_id', async (request) => {
		const type = (request.body as {type?: unknown} | null)?.type;
		if (type !== RelationshipTypes.BLOCKED) {
			const code = APIErrorCodes.NOT_IMPLEMENTED;
			throw fluxerError(request.method, request.path, 501, code, 'Друзей у KitsuLAN нет — только блокировка');
		}
		return setBlocked(request, true);
	}),

	/** Снять отношение: у KitsuLAN это всегда разблокировать. */
	route('DELETE', '/users/@me/relationships/:user_id', (request) => setBlocked(request, false)),
];
