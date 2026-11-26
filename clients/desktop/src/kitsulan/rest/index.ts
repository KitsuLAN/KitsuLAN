// SPDX-License-Identifier: AGPL-3.0-or-later

import type {HttpMethod, RestRequestOptions, RestResponse} from '@app/features/platform/types/TransportTypes';
import {bridgeRequest as bridge} from '@app/kitsulan/rest/RestBridge';
import {ROUTES} from '@app/kitsulan/rest/Routes';

/** Запрос Fluxer к API инстанса → команда ядра KitsuLAN (Р56). */
export function bridgeRequest<T>(
	method: HttpMethod,
	path: string,
	options: RestRequestOptions,
	baseUrl: string | null,
	token: string | null,
): Promise<RestResponse<T>> {
	return bridge<T>(ROUTES, method, path, options, baseUrl, token);
}
