// SPDX-License-Identifier: AGPL-3.0-or-later

import {profileConnection} from '@app/kitsulan/gateway/translate/Connections';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {type Route, route} from '@app/kitsulan/rest/RestBridge';
import {ConnectionTypes} from '@fluxer/constants/src/ConnectionConstants';
import type {
	CreateConnectionRequest,
	ReorderConnectionsRequest,
	UpdateConnectionRequest,
	VerifyAndCreateConnectionRequest,
} from '@fluxer/schema/src/domains/connection/ConnectionSchemas';

export const CONNECTION_ROUTES: ReadonlyArray<Route> = [
	route('GET', '/users/@me/connections', async ({api, signal}) => {
		const {connections} = await api.identity.listConnections({}, {signal});
		return connections.map(profileConnection);
	}),
	route('POST', '/users/@me/connections/oauth/:provider/authorize', async ({api, params, signal}) => {
		const {authorizeUrl} = await api.identity.beginOAuthConnection({providerId: params.provider}, {signal});
		if (new URL(authorizeUrl).protocol !== 'https:') throw new Error('Invalid authorization URL');
		return {authorize_url: authorizeUrl};
	}),
	route('POST', '/users/@me/connections', async (request) => {
		const {type, identifier} = request.body as CreateConnectionRequest;
		if (type !== ConnectionTypes.DOMAIN) throw invalidField(request, 'type');
		const result = await request.api.identity.beginDomainConnection({domain: identifier}, {signal: request.signal});
		return {type, id: result.domain, token: result.token, initiation_token: result.initiationToken, instructions: ''};
	}),
	route('POST', '/users/@me/connections/verify', async ({api, body, signal}) => {
		const {initiation_token: initiationToken} = body as VerifyAndCreateConnectionRequest;
		const {connection} = await api.identity.verifyDomainConnection({initiationToken}, {signal});
		if (!connection) throw new Error('Missing verified connection');
		return profileConnection(connection);
	}),
	route('PATCH', '/users/@me/connections/reorder', async ({api, body, signal}) => {
		const {connection_ids: ids} = body as ReorderConnectionsRequest;
		await api.identity.reorderConnections({ids: ids.map(snowflake)}, {signal});
	}),
	route('PATCH', '/users/@me/connections/:type/:id', async ({api, body, params, signal}) => {
		const {visibility_flags: visibilityFlags} = body as UpdateConnectionRequest;
		await api.identity.updateConnection({id: snowflake(params.id), visibilityFlags}, {signal});
	}),
	route('DELETE', '/users/@me/connections/:type/:id', async ({api, params, signal}) => {
		await api.identity.removeConnection({id: snowflake(params.id)}, {signal});
	}),
];
