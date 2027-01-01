// SPDX-License-Identifier: AGPL-3.0-or-later
// Папка релиза сохраняет все пути. Мелкие файлы отправляются пакетами,
// крупные — по частям. Манифест публикуется только после всех загрузок.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {blake3Hashes, blake3Hex} from '@app/kitsulan/files/Blake3';
import {fileExists, uploadInParts, uploadWhole} from '@app/kitsulan/files/KitsunebiUpload';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {batches, presence, uploadBatch} from './ReleaseBatch';

export interface ReleaseFileInput {
	readonly file: File;
	/** Путь в релизе: части через `/`. */
	readonly path: string;
}

export interface PublishInput {
	readonly channelId: bigint;
	readonly name: string;
	readonly version: string;
	readonly notes: string;
	readonly files: ReadonlyArray<ReleaseFileInput>;
}

export const releaseApi = (): KitsulanApi => createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);

const bytesOf = (hex: string): Uint8Array => Uint8Array.from(hex.match(/../gu) ?? [], (pair) => Number.parseInt(pair, 16));

/**
 * Пути файлов, выбранных папкой: без имени самой папки (`Клиент/Data/x.mpq` → `Data/x.mpq`), если все
 * файлы в ней; иначе — имена файлов.
 */
export function releasePaths(files: ReadonlyArray<File>): Array<ReleaseFileInput> {
	const relative = files.map((file) => file.webkitRelativePath || file.name);
	const roots = new Set(relative.map((path) => (path.includes('/') ? path.split('/')[0] : '')));
	const strip = roots.size === 1 && !roots.has('');
	return files.map((file, index) => ({
		file,
		path: strip ? relative[index].split('/').slice(1).join('/') : relative[index],
	}));
}

export async function publishRelease(
	input: PublishInput,
	onProgress: (done: number, total: number) => void,
	signal?: AbortSignal,
): Promise<void> {
	const api = releaseApi();
	const total = input.files.reduce((sum, {file}) => sum + file.size, 0);
	const large = currentLargeAttachmentBytes();
	const refs: Array<{path: string; blake3: Uint8Array}> = [];
	let done = 0;
	const advance = (size: number) => {
		done += size;
		onProgress(done, total);
	};
	const grant = (size: number, checkHashes?: Uint8Array) =>
		api.release.requestReleaseUpload({channelId: input.channelId, sizeBytes: BigInt(size), checkHashes}, {signal});
	const small: Array<{file: File; hex: string; hash: Uint8Array}> = [];
	const eligible = (file: File) => file.size > 0 && file.size <= 65536 && file.size < large;
	const candidates = input.files.map(({file}) => file).filter(eligible);
	const hashes = candidates.length ? await blake3Hashes(candidates, signal) : [];
	const single = async (file: File, hex: string) => {
		const upload = await grant(file.size);
		const report = (loaded: number) => onProgress(done + loaded, total);
		if (!(await fileExists(upload.uploadUrl, hex, upload.passport, signal))) {
			if (file.size >= large) await uploadInParts(upload.uploadUrl, upload.passport, file, report, signal);
			else await uploadWhole(upload.uploadUrl, upload.passport, file, report, signal);
		}
		advance(file.size);
	};
	for (const {file, path} of input.files) {
		const hex = eligible(file) ? hashes[small.length] : await blake3Hex(file, signal);
		const hash = bytesOf(hex);
		refs.push({path, blake3: hash});
		if (eligible(file)) small.push({file, hex, hash});
		else await single(file, hex);
	}
	if (small.length === 1) await single(small[0].file, small[0].hex);
	if (small.length > 1) {
		const unique = [...new Map(small.map((item) => [item.hex, item])).values()];
		const check = new Uint8Array(32 * unique.length);
		unique.forEach(({hash}, i) => check.set(hash, 32 * i));
		const info = await grant(Math.max(...unique.map(({file}) => file.size)), check);
		const limit = Math.min(info.batchLimit, 2_097_152);
		let useBatch = Boolean(limit && info.presence.length);
		const found = useBatch
			? await presence(check, info.presence, async (blob) => bytesOf(await blake3Hex(blob, signal)))
			: [];
		const missing = unique.filter((_, i) => !found[i]);
		const skipped = small.reduce((n, item) => n + item.file.size, 0) - missing.reduce((n, item) => n + item.file.size, 0);
		if (skipped) advance(skipped);
		for (const group of batches(missing, limit || 2_097_152)) {
			if (useBatch) useBatch = await uploadBatch(group, grant, advance, signal);
			if (!useBatch) {
				for (const {file, hex} of group) await single(file, hex);
			}
		}
	}
	signal?.throwIfAborted();
	await api.release.publishRelease(
		{channelId: input.channelId, name: input.name, version: input.version, notes: input.notes, files: refs},
		{signal},
	);
}

export interface ReleaseSources {
	/** Узел инстанса — адрес API; пусто — вложений нет. */
	readonly instance: string;
	readonly mirrors: ReadonlyArray<string>;
}

const sourcesCache = new Map<string, {readonly at: number; readonly sources: Promise<ReleaseSources>}>();
const SOURCES_TTL_MS = 5 * 60_000;

/** Источники публичного сообщества (В3): узел инстанса и зеркала; минут пять помнятся. */
export function releaseSources(channelId: string): Promise<ReleaseSources> {
	const cached = sourcesCache.get(channelId);
	if (cached !== undefined && Date.now() - cached.at < SOURCES_TTL_MS) return cached.sources;
	const sources = releaseApi()
		.release.getReleaseSources({channelId: BigInt(channelId)})
		.then(({instance, mirrors}) => ({instance, mirrors}));
	sourcesCache.set(channelId, {at: Date.now(), sources});
	sources.catch(() => sourcesCache.delete(channelId));
	return sources;
}

/** Заменить зеркала сообщества (В3). */
export async function setReleaseSources(channelId: string, mirrors: ReadonlyArray<string>): Promise<Array<string>> {
	const response = await releaseApi().release.setReleaseSources({channelId: BigInt(channelId), mirrors: [...mirrors]});
	sourcesCache.delete(channelId);
	return response.mirrors;
}

/** Снять релиз с публикации (Р307). */
export async function withdrawRelease(channelId: bigint, name: string): Promise<void> {
	await releaseApi().release.withdrawRelease({channelId, name});
}

/** Публичная страница релиза (Ш6): читается без входа и без ядра. */
export const releasePageUrl = (guildId: string, name: string): string =>
	`${window.location.origin}/r/${guildId}/${encodeURIComponent(name)}`;
