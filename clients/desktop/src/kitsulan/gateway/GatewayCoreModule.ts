// SPDX-License-Identifier: AGPL-3.0-or-later

import {clientInfo} from '@app/kitsulan/rest/Convert';
import {create, toBinary} from '@bufbuild/protobuf';
import {ClientInfoSchema} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import type {PresenceStatus} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import initCore, {GatewayCore} from '@pkgs/kitsulan_client_core/kitsulan_client_core';
import coreWasmUrl from '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm';

/** Событие ядра для интерфейса (`clients/core/src/wasm.rs`). */
export type CoreEvent =
	| {readonly type: 'state'; readonly state: 'connecting' | 'connected' | 'reconnecting' | 'disconnected'}
	/** `gateway.v1.ServerFrame` — уже по порядку `seq` и `pts`, без повторов. */
	| {readonly type: 'frame'; readonly bytes: Uint8Array}
	/** `message.v1.GetChannelChangesResponse` — догонка канала. */
	| {readonly type: 'changes'; readonly guildId: bigint; readonly channelId: bigint; readonly bytes: Uint8Array}
	/** Продолжать бессмысленно: 4003 — токен не принят, 4009 — сессия отозвана, 4008 — версия. */
	| {readonly type: 'fatal'; readonly code: number};

/** Сессия на одном инстансе. */
export interface CoreSession {
	/** `ws(s)://…/gateway` из описания инстанса. */
	readonly gatewayUrl: string;
	/** Адрес инстанса без `/rpc`: ядро само догоняет каналы по `GetChannelChanges`. */
	readonly rpcBaseUrl: string;
	readonly token: string;
	readonly status: PresenceStatus;
}

let loading: Promise<unknown> | null = null;

// Модуль грузится один раз на вкладку; неудачная загрузка не запоминается — следующая попытка
// начнёт заново.
function loadCore(): Promise<unknown> {
	loading ??= initCore({module_or_path: coreWasmUrl}).catch((error: unknown) => {
		loading = null;
		throw error;
	});
	return loading;
}

/** Ядро шлюза для сессии; запускает его владелец (`start`), он же освобождает (`free`). */
export async function createGatewayCore(
	session: CoreSession,
	onEvent: (event: CoreEvent) => void,
): Promise<GatewayCore> {
	await loadCore();
	const client = toBinary(ClientInfoSchema, create(ClientInfoSchema, clientInfo()));
	return new GatewayCore(session.gatewayUrl, session.rpcBaseUrl, session.token, client, session.status, onEvent);
}

export type {GatewayCore};
