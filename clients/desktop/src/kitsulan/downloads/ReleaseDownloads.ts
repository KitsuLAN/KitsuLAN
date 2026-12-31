// SPDX-License-Identifier: AGPL-3.0-or-later
import {frameBinding, onShellMessage, postToShell} from '@app/kitsulan/shell/FrameLink';
import type {ReleaseHistory, ReleaseResult} from '@app/kitsulan/shell/FrameProtocol';
import {makeAutoObservable, runInAction} from 'mobx';

const key = 'kitsulan.release-download-mode.v1';
function parse(value: string | null) {
	return value === 'auto' || value === 'full' ? value : 'standard';
}
type Mode = ReturnType<typeof parse>;
interface FileRequest {
	history?: ReleaseHistory;
	base: string;
	hash: string;
	size: number;
	name: string;
	ru: boolean;
}

export const nativeReleases = frameBinding?.nativeReleases === true;

class ReleaseDownloads {
	mode: Mode = 'standard';
	private pending = new Map<
		string,
		{
			id: string;
			name: string;
			size: number;
			done: number;
			cancelling: boolean;
			base: string;
			hash: string;
			running: boolean;
		}
	>();
	get active() {
		return [...this.pending.values()].find((item) => item.running) ?? null;
	}
	has(base: string, hash: string) {
		return [...this.pending.values()].some((item) => item.base === base && item.hash === hash);
	}

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
		if (!nativeReleases) return;
		try {
			this.mode = parse(localStorage.getItem(key));
		} catch {
			// Preferences remain in this window if storage is unavailable.
		}
		window.addEventListener('storage', (event) => {
			if (event.key === key || event.key === null)
				runInAction(() => {
					this.mode = parse(event.newValue);
				});
		});
		window.addEventListener('pagehide', () => {
			for (const id of this.pending.keys()) postToShell({type: 'cancel-release', id, keepPartial: true});
		});
	}

	select(value: string) {
		this.mode = parse(value);
		try {
			localStorage.setItem(key, this.mode);
		} catch {
			// Session only.
		}
	}

	cancel() {
		this.stop(false);
	}

	private stop(keepPartial: boolean) {
		if (!this.active || this.active.cancelling) return;
		this.active.cancelling = true;
		postToShell({type: 'cancel-release', id: this.active.id, keepPartial});
	}

	start(file: FileRequest): Promise<ReleaseResult> {
		if (!nativeReleases || this.mode === 'standard') return Promise.resolve('failed');
		if (this.has(file.base, file.hash)) return Promise.resolve('busy');
		const id = crypto.randomUUID();
		this.pending.set(id, {
			id,
			name: file.name,
			size: file.size,
			base: file.base,
			hash: file.hash,
			done: 0,
			cancelling: false,
			running: false,
		});
		return new Promise((resolve) => {
			const unsubscribe = onShellMessage((message) => {
				if (
					message.type !== 'release-result' &&
					message.type !== 'release-progress' &&
					message.type !== 'release-running'
				)
					return;
				if (message.id !== id) return;
				if (message.type === 'release-running') {
					runInAction(() => {
						const item = this.pending.get(id);
						if (item) item.running = message.running;
					});
					return;
				}
				if (message.type === 'release-progress') {
					runInAction(() => {
						if (this.active?.id === id) this.active.done = message.done;
					});
					return;
				}
				unsubscribe();
				runInAction(() => {
					this.pending.delete(id);
				});
				resolve(message.result);
			});
			postToShell({...file, type: 'download-release', id, update: this.mode === 'auto'});
		});
	}
}
export default new ReleaseDownloads();
