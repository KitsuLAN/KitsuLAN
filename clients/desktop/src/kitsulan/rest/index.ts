// SPDX-License-Identifier: AGPL-3.0-or-later

import type {HttpMethod, RestRequestOptions, RestResponse} from '@app/features/platform/types/TransportTypes';
import {type BridgeGateway, bridgeRequest as bridge} from '@app/kitsulan/rest/RestBridge';
import {ROUTES} from '@app/kitsulan/rest/Routes';

let currentGateway: () => BridgeGateway | null = () => null;

/**
 * Откуда мосту брать шлюз текущей учётной записи. Ставится один раз при сборке приложения
 * (`SetupHttp`), рядом с токеном для REST: тот же владелец, та же учётная запись.
 */
export function installBridgeGateway(provider: () => BridgeGateway | null): void {
	currentGateway = provider;
}

/** Шлюз текущей учётной записи — для своих команд слоя KitsuLAN мимо REST Fluxer (мутации). */
export function bridgeGateway(): BridgeGateway | null {
	return currentGateway();
}

/** Запрос Fluxer к API инстанса → команда ядра KitsuLAN (Р56). */
export function bridgeRequest<T>(
	method: HttpMethod,
	path: string,
	options: RestRequestOptions,
	baseUrl: string | null,
	token: string | null,
): Promise<RestResponse<T>> {
	return bridge<T>(ROUTES, method, path, options, baseUrl, token, currentGateway());
}
