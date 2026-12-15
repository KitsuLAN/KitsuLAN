// SPDX-License-Identifier: AGPL-3.0-or-later

import {id} from '@app/kitsulan/rest/Convert';
import {ConnectionTypes} from '@fluxer/constants/src/ConnectionConstants';
import type {ConnectionResponse} from '@fluxer/schema/src/domains/connection/ConnectionSchemas';
import type {ProfileConnection} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

export function profileConnection(row: ProfileConnection): ConnectionResponse {
	return {
		id: id(row.id),
		type: ConnectionTypes.DOMAIN,
		name: row.name,
		verified: true,
		visibility_flags: row.visibilityFlags,
		sort_order: row.sortOrder,
		provider_id: null,
		url: row.url,
	};
}
