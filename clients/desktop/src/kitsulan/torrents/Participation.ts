// SPDX-License-Identifier: AGPL-3.0-or-later
export type Mode = 'server' | 'direct';
export type Session = {token: string | null; endpoint: string};

export function participation(
	readSession: () => Session,
	onDirect: (current: () => boolean) => Promise<void>,
	onServer?: () => void | Promise<void>,
) {
	const {token, endpoint} = readSession();
	const current = () => {
		const now = readSession();
		return Boolean(token) && token === now.token && endpoint === now.endpoint;
	};
	return {
		initial: (onServer ? 'server' : 'direct') as Mode,
		hasServer: Boolean(onServer),
		async confirm(mode: Mode): Promise<boolean> {
			if (!current()) return false;
			if (mode === 'server') {
				if (!onServer) return false;
				await onServer();
			} else {
				await onDirect(current);
			}
			return current();
		},
	};
}
