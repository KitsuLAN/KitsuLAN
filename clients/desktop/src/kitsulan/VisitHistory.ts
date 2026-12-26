// SPDX-License-Identifier: AGPL-3.0-or-later

const WINDOW_MS = 7 * 24 * 60 * 60 * 1000;

interface VisitPage {
	readonly channelId: string;
	forEachBuffered(callback: (message: {id: string; timestamp: Date}) => void): void;
}

// Одно срабатывание на ближайшую границу канала, включая сообщения в буферах прокрутки.
export class VisitHistory {
	private readonly timers = new Map<string, ReturnType<typeof setTimeout>>();

	cancel(channelId: string): void {
		clearTimeout(this.timers.get(channelId));
		this.timers.delete(channelId);
	}

	reset(): void {
		for (const channelId of this.timers.keys()) this.cancel(channelId);
	}

	schedule(page: VisitPage, expire: (ids: Array<string>) => void): void {
		const {channelId} = page;
		this.cancel(channelId);
		let first = Infinity;
		page.forEachBuffered(({timestamp}) => {
			first = Math.min(first, timestamp.getTime() + WINDOW_MS);
		});
		if (!Number.isFinite(first)) return;
		const timer = setTimeout(() => {
			if (this.timers.get(channelId) !== timer) return;
			this.timers.delete(channelId);
			const floor = Date.now() - WINDOW_MS;
			const ids: Array<string> = [];
			page.forEachBuffered(({timestamp, id}) => {
				if (timestamp.getTime() < floor) ids.push(id);
			});
			// Повторное сохранение страницы после удаления запланирует следующую границу.
			if (ids.length > 0) expire(ids);
			else this.schedule(page, expire);
		}, Math.max(0, first + 1 - Date.now()));
		this.timers.set(channelId, timer);
	}
}
