// SPDX-License-Identifier: AGPL-3.0-or-later
// Публикация версии релиза (Р307): у каждого файла — BLAKE3, паспорт загрузки в публичный неймспейс
// сообщества и загрузка (уже есть на узле — не грузится, большой — по частям); затем `PublishRelease`
// с путями. Ядро ставит ссылки и закрепы, кладёт манифест и подписывает указатель. Ход — по байтам
// всех файлов.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {blake3Hex} from '@app/kitsulan/files/Blake3';
import {fileExists, uploadInParts, uploadWhole} from '@app/kitsulan/files/KitsunebiUpload';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';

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
	for (const {file, path} of input.files) {
		const hex = await blake3Hex(file, signal);
		const upload = await api.release.requestReleaseUpload(
			{channelId: input.channelId, sizeBytes: BigInt(file.size)},
			{signal},
		);
		const report = (loaded: number) => onProgress(done + loaded, total);
		if (!(await fileExists(upload.uploadUrl, hex, upload.passport, signal))) {
			if (file.size >= large) await uploadInParts(upload.uploadUrl, upload.passport, file, report, signal);
			else await uploadWhole(upload.uploadUrl, upload.passport, file, report, signal);
		}
		done += file.size;
		onProgress(done, total);
		refs.push({path, blake3: bytesOf(hex)});
	}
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
