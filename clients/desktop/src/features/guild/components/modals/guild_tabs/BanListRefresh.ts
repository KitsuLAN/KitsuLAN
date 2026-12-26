// SPDX-License-Identifier: AGPL-3.0-or-later

// The gateway does not broadcast bans. Only poll while the moderator is viewing the list.
export function watchBanList<T>(
	page: Pick<Document, 'hidden' | 'addEventListener' | 'removeEventListener'>,
	load: () => Promise<T>,
	apply: (value: T) => void,
	onError: (error: unknown, initial: boolean) => void,
) {
	let disposed = false;
	let pending = false;
	let loading = false;
	let initial = true;
	let timer: ReturnType<typeof setTimeout> | undefined;

	async function refresh() {
		clearTimeout(timer);
		if (disposed || page.hidden) return;
		if (loading) {
			pending = true;
			return;
		}
		loading = true;
		try {
			const result = await load();
			if (!disposed && !pending) {
				apply(result);
				initial = false;
			}
		} catch (error) {
			if (!disposed && !pending) {
				onError(error, initial);
				initial = false;
			}
		} finally {
			loading = false;
			if (!disposed && !page.hidden) {
				if (pending) {
					pending = false;
					void refresh();
				} else {
					timer = setTimeout(refresh, 10_000);
				}
			} else {
				pending = false;
			}
		}
	}

	page.addEventListener('visibilitychange', refresh);
	void refresh();
	return {
		refresh,
		stop() {
			disposed = true;
			clearTimeout(timer);
			page.removeEventListener('visibilitychange', refresh);
		},
	};
}
