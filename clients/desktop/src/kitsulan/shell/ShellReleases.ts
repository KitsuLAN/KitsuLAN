// SPDX-License-Identifier: AGPL-3.0-or-later
import type {FrameToShell, ReleaseResult, ShellToFrame} from '@app/kitsulan/shell/FrameProtocol';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {Channel, invoke} from '@tauri-apps/api/core';

type Post = (slot: string, message: ShellToFrame) => void;

type Details = {
	phase: string;
	sources: Array<{kind: 'lan' | 'patch' | 'origin'; label: string; bytes: number; bps: number; failed: boolean}>;
	charged: number | null;
};

type Panel = {
	identity: string;
	slot: string;
	id: string;
	name: string;
	size: number;
	done: number;
	ru: boolean;
	details: Details;
	result: ReleaseResult | null;
	cancelling: boolean;
};

class ShellReleases {
	private panel: Panel | null = null;
	private listeners = new Set<() => void>();
	subscribe = (listener: () => void) => {
		this.listeners.add(listener);
		return () => {
			this.listeners.delete(listener);
		};
	};
	snapshot = () => this.panel;
	private show(panel: Panel | null) {
		this.panel = panel;
		for (const listener of this.listeners) listener();
	}
	dismiss() {
		if (!this.current) this.show(null);
	}
	stop() {
		if (this.current && this.panel && !this.panel.cancelling) {
			this.show({...this.panel, cancelling: true});
			this.cancel(this.current.id);
		}
	}

	private current: {slot: string; id: string} | null = null;

	private cancel(id: string, keepPartial = false) {
		const owner = this.current;
		void invoke('cancel_release', {id, keepPartial}).catch(() => {
			if (this.current === owner && this.panel) this.show({...this.panel, cancelling: false});
		});
	}

	retain(identities: Map<string, string>) {
		if (this.panel && identities.get(this.panel.slot) !== this.panel.identity) {
			this.show(null);
			if (this.current) this.cancel(this.current.id, true);
		}
	}

	receive(slot: string, message: FrameToShell, post: Post, visible: boolean, identity = ''): boolean {
		if (message.type === 'cancel-release') {
			if (this.current?.slot === slot && this.current.id === message.id)
				this.cancel(message.id, message.keepPartial === true);
			return true;
		}
		if (message.type !== 'download-release') return false;
		const {id, base, hash, size, name, update, ru} = message;
		const reply = (result: ReleaseResult) => post(slot, {type: 'release-result', id, result});
		if (!nativeShell || !visible || this.current) {
			reply(this.current ? 'busy' : 'failed');
			return true;
		}
		const owner = {slot, id};
		this.current = owner;
		this.show({
			identity,
			slot,
			id,
			name,
			size,
			ru,
			done: 0,
			result: null,
			cancelling: false,
			details: {phase: 'waiting', sources: [], charged: null},
		});
		const finish = (result: ReleaseResult, summary?: Details) => {
			if (this.current !== owner) return;
			this.current = null;
			if (!this.panel) return;
			this.show({
				...this.panel,
				result,
				details: summary ?? this.panel.details,
				done: summary ? size : this.panel.done,
				cancelling: false,
			});
			reply(result);
		};
		const progress = new Channel<number>();
		progress.onmessage = (done) => {
			if (this.current !== owner || !this.panel) return;
			this.show({...this.panel, done});
			post(slot, {type: 'release-progress', id, done});
		};
		// Detailed source data belongs to the native shell, never to an account frame.
		const details = new Channel<Details>();
		details.onmessage = (value) => {
			if (this.current === owner && this.panel) this.show({...this.panel, details: value});
		};
		void invoke<['full' | 'patch', Details]>('download_release', {
			id,
			slot,
			input: {base, hash, size, name, update, ru},
			progress,
			details,
			history: update ? message.history : undefined,
		}).then(
			([result, summary]) => finish(result, summary),
			(error: unknown) => {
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
			},
		);
		return true;
	}
}

export default new ShellReleases();
