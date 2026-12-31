// SPDX-License-Identifier: AGPL-3.0-or-later
import type {FrameToShell, ReleaseResult} from './FrameProtocol';

export type Request = Extract<FrameToShell, {type: 'download-release'}>;
export type SavedRelease = {
	slot: string;
	owner: string;
	priority: number;
	done: number;
	file: Omit<Request, 'type' | 'id'>;
};

const key = 'kitsulan.shell.release-queue.v1';
const digest = (v: unknown) => typeof v === 'string' && /^[a-f0-9]{64}$/i.test(v);
const text = (v: unknown, limit: number) => typeof v === 'string' && v.length > 0 && v.length <= limit;

// Whitelist both incoming frame data and stored records. Do not retain native
// selections, frame IDs, network permissions, source statistics or extra fields.
export function record(value: SavedRelease): SavedRelease | null {
	if (!value?.file) return null;
	const {slot, owner, priority, done, file} = value;
	const {base, hash, name, size, update, ru, history} = file;
	if (
		!text(slot, 128) || !text(owner, 8192) || ![-1, 0, 1].includes(priority) ||
		!Number.isSafeInteger(done) || done < 0 || done > size ||
		!Number.isSafeInteger(size) || size <= 0 || size > 16 * 1024 ** 3 ||
		!text(base, 2048) || !/^https?:\/\//i.test(base) || /[@\\?#\s]/.test(base) ||
		!URL.canParse(base) || !digest(hash) || !text(name, 255) || /[\/\\\x00-\x1f]/.test(name) ||
		typeof update !== 'boolean' || typeof ru !== 'boolean'
	) return null;
	const clean: SavedRelease = {slot, owner, priority, done, file: {base, hash, name, size, update, ru}};
	if (update && history) {
		const {release, path, manifests} = history;
		if (text(release, 256) && text(path, 4096) && !/^(?:[\\/]|[a-z]:)/i.test(path) &&
			Array.isArray(manifests) && manifests.length <= 6 && manifests.every(digest)) {
			clean.file = {...clean.file, history: {release, path, manifests: [...manifests]}};
		}
	}
	return clean;
}

export class ReleaseQueueStorage {
	private last = '';
	constructor(private readonly storage: Storage) {}

	read(): SavedRelease[] {
		try {
			const raw = this.storage.getItem(key);
			if (!raw || raw.length > 2_000_000) return [];
			const rows = JSON.parse(raw);
			if (!Array.isArray(rows) || rows.length > 32) return [];
			const accepted: SavedRelease[] = [];
			for (const row of rows) {
				const item = record(row);
				if (!item || accepted.some((r) => r.slot === item.slot && r.file.base === item.file.base && r.file.hash === item.file.hash)) continue;
				accepted.push(item);
			}
			return accepted;
		} catch {
			return [];
		}
	}

	write(rows: SavedRelease[]) {
		try {
			const encoded = JSON.stringify(rows);
			if (encoded === this.last) return;
			if (rows.length) this.storage.setItem(key, encoded);
			else this.storage.removeItem(key);
			this.last = encoded;
		} catch {
			// Prefer dropping stale records to bringing back cancelled downloads.
			this.last = '';
			try { this.storage.removeItem(key); } catch {}
		}
	}
}

export type Entry = SavedRelease & {id: string; at: number; result: ReleaseResult};
const historyKey = 'kitsulan.shell.release-history.v1';
const results: ReleaseResult[] = ['full', 'patch', 'cancelled', 'busy', 'exists', 'stale', 'integrity', 'failed'];

export class ReleaseLog {
	private entries: Entry[] = [];
	private storage?: Storage;

	initialize(storage: Storage) {
		this.storage = storage;
		try {
			const raw = storage.getItem(historyKey);
			if (!raw || raw.length > 4_000_000) return;
			const rows = JSON.parse(raw);
			if (!Array.isArray(rows)) return;
			const counts = new Map<string, number>();
			for (const row of rows) {
				const saved = record(row);
				if (!saved || !results.includes(row.result) || !Number.isSafeInteger(row.at) ||
					row.at <= 0 || row.at > 8640000000000000) continue;
				const count = counts.get(saved.slot) ?? 0;
				if (count >= 30) continue;
				counts.set(saved.slot, count + 1);
				this.entries.push({...saved, at: row.at, result: row.result, id: crypto.randomUUID()});
			}
		} catch {}
	}

	private save() {
		try {
			if (!this.entries.length) this.storage?.removeItem(historyKey);
			else this.storage?.setItem(historyKey, JSON.stringify(this.entries.map(({id: _, ...row}) => row)));
		} catch {
			try { this.storage?.removeItem(historyKey); } catch {}
		}
	}

	add(data: SavedRelease, result: ReleaseResult) {
		const saved = record(data);
		if (!saved) return;
		const mine = this.list(saved.slot, saved.owner).slice(0, 29);
		this.entries = [
			{...saved, result, at: Date.now(), id: crypto.randomUUID()},
			...mine,
			...this.entries.filter((e) => e.slot !== saved.slot),
		];
		this.save();
	}

	list(slot: string, owner?: string) {
		return this.entries.filter((e) => e.slot === slot && e.owner === owner);
	}

	remove(matches: (e: Entry) => boolean) {
		const next = this.entries.filter((e) => !matches(e));
		if (next.length === this.entries.length) return;
		this.entries = next;
		this.save();
	}
}
