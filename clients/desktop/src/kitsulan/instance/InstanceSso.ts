// SPDX-License-Identifier: AGPL-3.0-or-later
import type {ConnectionProvider} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';

const providers = new Map<string, ReadonlyArray<Pick<ConnectionProvider, 'id' | 'name'>>>();
export function rememberSso(base: string, rows: ReadonlyArray<ConnectionProvider>) {
	providers.set(
		base.replace(/\/+$/, ''),
		rows.filter((row) => row.loginEnabled).map(({id, name}) => ({id, name})),
	);
}
export function ssoProviders(base?: string) {
	return providers.get(base?.replace(/\/+$/, '') ?? '') ?? [];
}
