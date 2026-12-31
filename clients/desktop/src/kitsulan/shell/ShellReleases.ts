// SPDX-License-Identifier: AGPL-3.0-or-later
import type {FrameToShell, ReleaseResult, ShellToFrame} from '@app/kitsulan/shell/FrameProtocol';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {Channel, invoke} from '@tauri-apps/api/core';

type Post = (slot: string, message: ShellToFrame) => void;

class ShellReleases {
	private current: {slot: string; id: string} | null = null;

	private cancel(id: string, keepPartial = false) {
		void invoke('cancel_release', {id, keepPartial}).catch(() => {});
	}

	retain(slots: Set<string>) {
		if (this.current && !slots.has(this.current.slot)) this.cancel(this.current.id, true);
	}

	receive(slot: string, message: FrameToShell, post: Post, visible: boolean): boolean {
		if (message.type === 'cancel-release') {
			if (this.current?.slot === slot && this.current.id === message.id) this.cancel(message.id, message.keepPartial === true);
			return true;
		}
		if (message.type !== 'download-release') return false;
		const {id, base, hash, size, name, update, ru} = message;
		const reply = (result: ReleaseResult) => post(slot, {type: 'release-result', id, result});
		if (!nativeShell || !visible || this.current) {
			reply(this.current ? 'busy' : 'failed');
			return true;
		}
		this.current = {slot, id};
		const finish = (result: ReleaseResult) => {
			this.current = null;
			reply(result);
		};
		const progress = new Channel<number>();
		progress.onmessage = (done) => post(slot, {type: 'release-progress', id, done});
		void invoke<'full' | 'patch'>('download_release', {
			id, slot, input: {base, hash, size, name, update, ru}, progress,
			history: update ? message.history : undefined,
		})
			.then(finish, (error: unknown) => {
				switch (error) {
					case 'cancelled':
					case 'exists':
					case 'busy':
					case 'stale':
					case 'integrity':
						finish(error);
						break;
					default:
						finish('failed');
				}
			});
		return true;
	}
}

export default new ShellReleases();
