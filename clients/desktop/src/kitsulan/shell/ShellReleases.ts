// SPDX-License-Identifier: AGPL-3.0-or-later
import type {FrameToShell, ReleaseResult, ShellToFrame} from '@app/kitsulan/shell/FrameProtocol';
import {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {ReleaseLog, ReleaseQueueStorage, type Entry, record, type Request, type SavedRelease} from './ReleaseQueueStorage';
import {allowed, defaults, type DownloadPolicy, policyKey, validPolicy} from './DownloadPolicy';
import {Channel, invoke} from '@tauri-apps/api/core';

type Post = (slot: string, message: ShellToFrame) => void;

type Details = {
	phase: string;
	sources: Array<{kind: 'lan' | 'patch' | 'origin'; label: string; bytes: number; bps: number; failed: boolean}>;
	charged: number | null;
};

type Status = 'queued' | 'running' | 'pausing' | 'paused' | 'cancelling' | 'finished';
type Panel = {
	slot: string;
	id: string;
	name: string;
	size: number;
	done: number;
	ru: boolean;
	details: Details;
	result: ReleaseResult | null;
	status: Status;
	priority: number;
	restored: boolean;
};
type Job = {
	panel: Panel;
	request: Request;
	post: Post;
	identity: string;
	checkpoint: boolean;
	removed: boolean;
	keep: boolean;
	scheduledPause?: boolean;
};
const emptyDetails = (): Details => ({phase: 'waiting', sources: [], charged: null});
const byPriority = (a: Job, b: Job) => b.panel.priority - a.panel.priority;

export class ShellReleases {
	private storage?: ReleaseQueueStorage;
	private settingsStorage?: Storage;
	policy = defaults;
	cacheBytes: number | null = null;
	private sweeping = false;
	private sweepDue = false;
	private open = true;

	constructor(private readonly now = () => new Date()) {}

	get outsideSchedule() {
		return !this.open;
	}

	configure(policy: DownloadPolicy) {
		if (!validPolicy(policy)) return false;
		try {
			this.settingsStorage?.setItem(policyKey, JSON.stringify(policy));
		} catch { return false; }
		this.policy = {...policy, trim: policy.cacheMiB > 0 && policy.trim};
		this.sweepDue = true;
		this.tick(true);
		return true;
	}

	tick(force = false) {
		if (this.closing) return;
		const open = allowed(this.policy, this.now());
		const current = this.current?.panel;
		if (!open && current?.status === 'running' && !['waiting', 'verify'].includes(current.details.phase)) {
			this.open = false;
			this.pause(current.id, true);
		} else if (force || open !== this.open) {
			this.pump();
		}
	}

	checkCache() {
		this.sweepDue = true;
		this.pump();
	}

	private sweep() {
		this.sweepDue = false;
		this.sweeping = true;
		this.cacheBytes = null;
		const keys = [...this.waiting, ...this.jobs.filter((j) => !j.panel.result)
			.map((j) => ({slot: j.panel.slot, file: j.request}))];
		void invoke<number>('release_cache_budget', {
			protected: keys.map(({slot, file: {base, hash, size}}) => ({slot, base, hash, size})),
			limit: this.policy.cacheMiB * 1048576,
			trim: this.policy.trim && this.policy.cacheMiB > 0,
		}).then((n) => {this.cacheBytes = n;}, () => {this.cacheBytes = null;}).finally(() => {
			this.sweeping = false;
			this.pump();
		});
	}
	private readonly log = new ReleaseLog();
	private readonly identities = new Map<string, string>();

	history(slot: string) {
		return this.log.list(slot, this.owners.get(slot));
	}

	clearHistory(slot: string) {
		this.log.remove((entry) => entry.slot === slot);
		for (const job of this.jobs) {
			if (job.panel.slot === slot && job.panel.status === 'finished') this.forget(job);
		}
		this.publish(false);
	}

	hasPending(entry: Entry) {
		return this.jobs.some(({panel, request}) =>
			panel.slot === entry.slot && !panel.result && request.base === entry.file.base && request.hash === entry.file.hash,
		);
	}

	retry(entry: Entry) {
		const {slot, file, priority} = entry;
		const identity = this.identities.get(slot);
		if (!identity || !this.history(slot).includes(entry) || this.closing || this.hasPending(entry) ||
			(this.visible && !this.visible.has(slot)) ||
			this.jobs.filter((j) => !j.panel.result).length + this.waiting.length >= 32) return false;
		const job = this.create(slot, identity, {...file, type: 'download-release', id: crypto.randomUUID()}, () => {});
		job.panel.priority = priority;
		this.pump();
		return true;
	}

	async cache(entry: Entry, clear: boolean) {
		if (!this.history(entry.slot).includes(entry) || this.hasPending(entry) || this.current) throw 'busy';
		const {base, hash, name, size, update, ru} = entry.file;
		const result = await invoke<number>('release_cache', {slot: entry.slot, input: {base, hash, name, size, update, ru}, clear});
		if (clear) this.cacheBytes = null;
		return result;
	}
	private waiting: SavedRelease[] = [];
	private owners = new Map<string, string>();
	private closing = false;

	initialize(storage: Storage | null) {
		if (!nativeShell || !storage || this.storage) return;
		this.settingsStorage = storage;
		try {
			const stored = JSON.parse(storage.getItem(policyKey) ?? 'null');
			if (validPolicy(stored)) this.policy = stored;
		} catch {}
		this.sweepDue = this.policy.cacheMiB > 0;
		this.storage = new ReleaseQueueStorage(storage);
		this.log.initialize(storage);
		this.waiting = this.storage.read();
	}

	// Slot revisions are process-local. Persist only the stable account and server.
	identify(slot: string, identity: string, owner: string) {
		if (!nativeShell || this.closing) return;
		// The frame can report its new account before React reconciles the slots.
		// Never write the previous account's requests under the new owner.
		this.dropStale((job) => job.panel.slot === slot && job.identity !== identity);
		this.log.remove((e) => e.slot === slot && e.owner !== owner);
		this.identities.set(slot, identity);
		this.owners.set(slot, owner);
		const rows = this.waiting.filter((r) => r.slot === slot && r.owner === owner);
		this.waiting = this.waiting.filter((r) => r.slot !== slot);
		for (const {file, priority, done} of rows) {
			const request: Request = {...file, type: 'download-release', id: crypto.randomUUID()};
			// A new frame has no outstanding promise for a restored request.
			const job = this.create(slot, identity, request, () => {});
			job.panel = {...job.panel, status: 'paused', restored: true, priority, done};
		}
		this.publish();
	}

	private save() {
		if (!this.storage || this.closing) return;
		const rows = [...this.waiting];
		for (const job of this.jobs) {
			const {slot, priority, done, status} = job.panel;
			const owner = this.owners.get(slot);
			if (!owner || status === 'finished' || (status === 'cancelling' && !job.keep)) continue;
			const item = record({slot, owner, priority, done, file: job.request});
			if (item) rows.push(item);
		}
		this.storage.write(rows);
	}

	shutdown() {
		this.save();
		this.closing = true;
		this.retain(new Map());
	}

	private jobs: Job[] = [];
	private current: Job | null = null;
	private visible: Set<string> | null = null;
	private panels: Panel[] = [];
	private listeners = new Set<() => void>();
	subscribe = (listener: () => void) => {
		this.listeners.add(listener);
		return () => {
			this.listeners.delete(listener);
		};
	};
	snapshot = () => this.panels;
	private publish(persist = true) {
		if (persist) this.save();
		this.panels = this.jobs
			.filter((j) => !j.removed)
			.sort((a, b) => Number(b === this.current) - Number(a === this.current) || byPriority(a, b))
			.map((j) => ({...j.panel}));
		for (const listener of this.listeners) listener();
	}
	private find(id: string) {
		return this.jobs.find((j) => j.panel.id === id && !j.removed);
	}
	private forget(job: Job) {
		job.removed = true;
		this.jobs = this.jobs.filter((j) => j !== job);
	}
	dismiss(id: string) {
		const job = this.find(id);
		if (job?.panel.status === 'finished') {
			this.forget(job);
			this.publish();
		}
	}
	priority(id: string, priority: number) {
		const job = this.find(id);
		if (!job || ![-1, 0, 1].includes(priority)) return;
		job.panel.priority = priority;
		this.publish();
	}
	pause(id: string, scheduled = false) {
		const job = this.find(id);
		if (!job) return;
		if (job.panel.status === 'queued') {
			job.panel.status = 'paused';
			this.publish();
		} else if (job.panel.status === 'running' && !['waiting', 'verify'].includes(job.panel.details.phase)) {
			job.scheduledPause = scheduled;
			job.panel.status = 'pausing';
			this.publish();
			void invoke('cancel_release', {id, pause: true}).catch(() => {
				if (this.current !== job) return;
				job.scheduledPause = false;
				const cancelPending = job.panel.status === 'cancelling';
				job.panel.status = 'running';
				if (cancelPending) this.cancel(job, job.keep);
				else this.publish();
			});
		}
	}
	resume(id: string) {
		const job = this.find(id);
		if (job?.panel.status !== 'paused') return;
		job.panel.status = 'queued';
		this.pump();
	}
	stop(id: string) {
		const job = this.find(id);
		if (job) this.cancel(job, false);
	}
	private cancel(job: Job, keepPartial: boolean) {
		const panel = job.panel;
		if (panel.status === 'finished' || panel.status === 'cancelling') return;
		job.keep = keepPartial;
		if (panel.status === 'pausing') {
			panel.status = 'cancelling';
			this.publish();
			return;
		}
		panel.status = 'cancelling';
		if (job !== this.current && !job.checkpoint) {
			this.finish(job, 'cancelled');
			return;
		}
		const discardCheckpoint = job !== this.current;
		this.publish();
		void invoke('cancel_release', {id: panel.id, keepPartial}).then(
			() => {
				if (discardCheckpoint && !job.removed) this.finish(job, 'cancelled');
			},
			() => {
				if (discardCheckpoint && !job.removed && panel.status === 'cancelling') {
					panel.status = 'paused';
					this.publish();
				} else if (this.current === job && !job.removed) {
					panel.status = 'running';
					this.publish();
				}
			},
		);
	}
	retain(identities: Map<string, string>, owners?: Map<string, string>) {
		if (owners) {
			this.log.remove((entry) => owners.get(entry.slot) !== entry.owner);
			for (const [slot, id] of this.identities) if (identities.get(slot) !== id) this.identities.delete(slot);
			this.waiting = this.waiting.filter((r) => owners.get(r.slot) === r.owner);
			for (const [slot, owner] of this.owners) if (owners.get(slot) !== owner) this.owners.delete(slot);
		}
		this.dropStale((job) => identities.get(job.panel.slot) !== job.identity);
		this.publish();
	}
	private dropStale(predicate: (job: Job) => boolean) {
		const stale = this.jobs.filter(predicate);
		for (const job of stale) this.forget(job);
		for (const job of stale) this.cancel(job, true);
	}
	setVisible(slots: Set<string>) {
		this.visible = slots;
		this.pump();
	}
	receive(slot: string, message: FrameToShell, post: Post, visible: boolean, identity = ''): boolean {
		if (message.type === 'cancel-release') {
			const job = this.jobs.find(
				(j) => j.panel.slot === slot && j.request.id === message.id && j.identity === identity,
			);
			if (job) this.cancel(job, message.keepPartial === true);
			return true;
		}
		if (message.type !== 'download-release') return false;
		const {id, base, hash} = message;
		const pending = this.jobs.filter((j) => j.panel.status !== 'finished');
		const duplicate = pending.some(
			(j) => j.panel.slot === slot && (j.request.id === id || (j.request.base === base && j.request.hash === hash)),
		);
		if (!nativeShell || !visible || duplicate || this.closing || pending.length + this.waiting.length >= 32) {
			post(slot, {type: 'release-result', id, result: !nativeShell || !visible ? 'failed' : 'busy'});
			return true;
		}
		for (const job of this.jobs) if (job.panel.slot === slot && job.panel.status === 'finished') this.forget(job);
		// The frame's request ID never grants access to a native paused selection.
		this.create(slot, identity, message, post);
		this.pump();
		return true;
	}
	private create(slot: string, identity: string, message: Request, post: Post) {
		const {name, size, ru} = message;
		const job: Job = {
			identity,
			request: message,
			post,
			checkpoint: false,
			removed: false,
			keep: false,
			panel: {
				slot,
				id: crypto.randomUUID(),
				name,
				size,
				ru,
				done: 0,
				result: null,
				status: 'queued',
				priority: 0,
				restored: false,
				details: emptyDetails(),
			},
		};
		this.jobs.push(job);
		return job;
	}
	private finish(job: Job, result: ReleaseResult, summary?: Details) {
		if (job === this.current) this.current = null;
		if (this.policy.cacheMiB) this.sweepDue = true;
		if (!job.removed) {
			const {slot} = job.panel;
			if (job.keep && this.storage && result === 'cancelled') {
				job.panel.status = 'paused';
				job.panel.restored = true;
				job.checkpoint = false;
				job.keep = false;
				job.post(slot, {type: 'release-result', id: job.request.id, result});
				job.post = () => {};
				this.pump();
				return;
			}
			for (const other of this.jobs)
				if (other.panel.slot === slot && other.panel.status === 'finished') this.forget(other);
			job.panel.status = 'finished';
			job.panel.result = result;
			const owner = this.owners.get(slot);
			if (owner) {
				this.log.add({
					slot, owner, priority: job.panel.priority, done: summary ? job.panel.size : job.panel.done, file: job.request,
				}, result);
			}
			if (summary) {
				job.panel.details = summary;
				job.panel.done = job.panel.size;
			}
			job.post(slot, {type: 'release-result', id: job.request.id, result});
		}
		this.pump();
	}
	private pump() {
		if (this.closing) return;
		this.open = allowed(this.policy, this.now());
		if (!this.current && !this.sweeping && this.sweepDue) this.sweep();
		if (this.open && !this.current && !this.sweeping) {
			const next = this.jobs
				.filter((j) => j.panel.status === 'queued' && (!this.visible || this.visible.has(j.panel.slot)))
				.sort(byPriority)[0];
			if (next) this.launch(next);
		}
		this.publish();
	}
	private launch(job: Job) {
		this.current = job;
		this.cacheBytes = null;
		const {slot, id} = job.panel;
		const {base, hash, name, size, update, ru, history} = job.request;
		const resume = job.checkpoint;
		job.checkpoint = false;
		job.panel.status = 'running';
		job.panel.restored = false;
		if (!resume) job.panel.done = 0;
		const initial = emptyDetails();
		job.panel.details = initial;
		job.post(slot, {type: 'release-running', id: job.request.id, running: true});
		let live = true;
		const progress = new Channel<number>();
		progress.onmessage = (done) => {
			if (!live || job.removed) return;
			const changed = Math.floor(job.panel.done / 1048576) !== Math.floor(done / 1048576);
			job.panel.done = done;
			this.publish(changed);
			job.post(slot, {type: 'release-progress', id: job.request.id, done});
		};
		const details = new Channel<Details>();
		details.onmessage = (value) => {
			if (!live || job.removed) return;
			job.panel.details = value;
			this.tick();
			this.publish(false);
		};
		void invoke<['full' | 'patch', Details]>('download_release', {
			id,
			slot,
			resume,
			input: {base, hash, size, name, update, ru},
			limits: {origin: this.policy.originKiB * 1024, lan: this.policy.lanKiB * 1024},
			progress,
			details,
			history: update ? history : undefined,
		}).then(
			([result, summary]) => {
				live = false;
				this.finish(job, result, summary);
			},
			(error: unknown) => {
				live = false;
				if (error === 'paused') {
					this.current = null;
					job.checkpoint = true;
					if (this.policy.cacheMiB) this.sweepDue = true;
					const discard = job.removed || job.panel.status === 'cancelling';
					job.panel.status = job.scheduledPause && !discard ? 'queued' : 'paused';
					job.scheduledPause = false;
					if (!job.removed) job.post(slot, {type: 'release-running', id: job.request.id, running: false});
					if (discard) this.cancel(job, job.keep);
					this.pump();
					return;
				}
				switch (error) {
					case 'cancelled':
					case 'exists':
					case 'busy':
					case 'stale':
					case 'integrity':
						this.finish(job, error);
						break;
					default:
						this.finish(job, 'failed');
				}
			},
		);
	}
}
export default new ShellReleases();
