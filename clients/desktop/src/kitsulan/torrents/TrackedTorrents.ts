// SPDX-License-Identifier: AGPL-3.0-or-later
// Чужие торренты сообщений (Р357): ядро шлёт `Message.torrents` — `.torrent`-вложения и magnet-ссылки,
// которые сводит трекер сообщества (узел Kitsunebi знакомит участников в рое, сам ничего не хранит и не
// раздаёт). Переводчик сообщений кладёт их сюда по id сообщения, блок (`TrackedTorrentsBlock`) читает:
// модель сообщения Fluxer о торрентах не знает. Правка приходит новым сообщением и заменяет запись.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {passParam} from '@kitsulan/files/src/KitsunebiUrl';
import {exchangeNodeKey} from '@kitsulan/files/src/NodeKey';
import type {Attachment, TrackedTorrent as WireTorrent} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import {observable, runInAction} from 'mobx';

export interface TrackedTorrent {
	/** Хеш v1 (SHA-1), hex; нет — торрент только v2. */
	readonly v1: string | null;
	/** Хеш v2 (SHA-256), hex; нет — торрент только v1. */
	readonly v2: string | null;
	readonly name: string;
	/** У magnet-ссылки — 0: размер знает только сам торрент. */
	readonly sizeBytes: number;
	readonly fileCount: number;
	/** BLAKE3 `.torrent`-вложения, hex; null — magnet-ссылка текста. */
	readonly attachment: string | null;
}

const hex = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
const EMPTY: ReadonlyArray<TrackedTorrent> = [];

// Записи неизменяемые, карта неглубокая — как у версий релизов.
const byMessage = observable.map<string, ReadonlyArray<TrackedTorrent>>({}, {deep: false});

export function rememberTorrents(
	messageId: string,
	torrents: ReadonlyArray<WireTorrent>,
	attachments: ReadonlyArray<Attachment>,
): void {
	if (torrents.length === 0 && !byMessage.has(messageId)) return;
	const list = torrents.map(
		(t): TrackedTorrent => ({
			v1: t.infoHash.length > 0 ? hex(t.infoHash) : null,
			v2: t.infoHashV2.length > 0 ? hex(t.infoHashV2) : null,
			name: t.name,
			sizeBytes: Number(t.size),
			fileCount: t.fileCount,
			attachment:
				t.attachmentIndex !== undefined && attachments[t.attachmentIndex] !== undefined
					? hex(attachments[t.attachmentIndex].blake3)
					: null,
		}),
	);
	runInAction(() => {
		if (list.length === 0) byMessage.delete(messageId);
		else byMessage.set(messageId, list);
	});
}

export const torrentsOf = (messageId: string): ReadonlyArray<TrackedTorrent> => byMessage.get(messageId) ?? EMPTY;

// --- Пропуск в рой канала: трекер и `.torrent` с ним ---

interface Pass {
	readonly blobUrl: string;
	/** Ключ узла (Р366); узел ключа не дал — паспорт ядра. */
	readonly pass: string;
	readonly announceUrl: string;
	readonly expiresAtMs: number;
}

// Пропуск один на весь день (ядро округляет окно): берём заранее, чтобы копирование шло в том же нажатии —
// WebKit (окно Tauri) не даёт писать в буфер после ожидания ответа.
const passes = new Map<string, Pass>();
const MARGIN_MS = 60 * 60 * 1000;

const fresh = (pass: Pass | undefined): pass is Pass =>
	pass !== undefined && pass.expiresAtMs - MARGIN_MS > Date.now();

export const cachedPass = (channelId: string): Pass | null => {
	const pass = passes.get(channelId);
	return fresh(pass) ? pass : null;
};

export async function swarmPass(channelId: string): Promise<Pass> {
	const cached = passes.get(channelId);
	if (fresh(cached)) return cached;
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	const answer = await api.message.getAttachmentSwarmPass({channelId: BigInt(channelId)});
	// Трекер с ключом в пути — `{узел}/v1/ns/{неймспейс}/swarm/{ключ}/announce`; без ключа — адрес ядра.
	const key = await exchangeNodeKey(answer.blobUrl, answer.passport);
	const namespaceUrl = answer.blobUrl.replace(/\/blob$/u, '');
	const pass: Pass = {
		blobUrl: answer.blobUrl,
		pass: key?.key ?? answer.passport,
		announceUrl: key === null ? answer.announceUrl : `${namespaceUrl}/swarm/${key.key}/announce`,
		expiresAtMs: Number(answer.expiresAtMs),
	};
	passes.set(channelId, pass);
	return pass;
}

/** `.torrent`-вложение с трекером сообщества первым: узел отдаёт его файлом. */
export function trackedTorrentUrl(pass: Pass, torrent: TrackedTorrent): string | null {
	if (torrent.attachment === null) return null;
	const url = new URL(`${pass.blobUrl}/${torrent.attachment}/tracked`);
	url.searchParams.set(passParam(pass.pass), pass.pass);
	return url.toString();
}

/**
 * magnet-ссылка с трекером сообщества: исходная ссылка из текста (её трекеры, веб-сиды и прочее остаются) и
 * `tr=` трекера сообщества; исходной нет — собранная по хешам и имени.
 */
export function magnetWithTracker(pass: Pass, torrent: TrackedTorrent, content: string): string {
	const tracker = `tr=${encodeURIComponent(pass.announceUrl)}`;
	const original = originalMagnet(torrent, content);
	if (original !== null) return `${original}&${tracker}`;
	const parts = [
		...(torrent.v1 !== null ? [`xt=urn:btih:${torrent.v1}`] : []),
		...(torrent.v2 !== null ? [`xt=urn:btmh:1220${torrent.v2}`] : []),
		...(torrent.name !== '' ? [`dn=${encodeURIComponent(torrent.name)}`] : []),
		tracker,
	];
	return `magnet:?${parts.join('&')}`;
}

const MAGNET = /magnet:\?[^\s<>"'`|[\]]+/giu;

function originalMagnet(torrent: TrackedTorrent, content: string): string | null {
	for (const [found] of content.matchAll(MAGNET)) {
		const uri = trimParen(found);
		const hashes = topics(uri);
		const same = (torrent.v1 !== null && hashes.has(torrent.v1)) || (torrent.v2 !== null && hashes.has(torrent.v2));
		if (same) return uri;
	}
	return null;
}

// Закрывающая скобка Markdown-ссылки `[…](magnet:…)` — не часть адреса (как у ядра).
function trimParen(uri: string): string {
	const open = uri.split('(').length - 1;
	const close = uri.split(')').length - 1;
	return uri.endsWith(')') && open < close ? uri.slice(0, -1) : uri;
}

// Хеши `xt` ссылки — hex в нижнем регистре: v1 (hex или base32) и v2 (multihash SHA-256).
function topics(uri: string): Set<string> {
	const hashes = new Set<string>();
	for (const pair of uri.slice('magnet:?'.length).split('&')) {
		const [key, value = ''] = pair.split('=', 2);
		if (key !== 'xt' && !key.startsWith('xt.')) continue;
		const topic = safeDecode(value).toLowerCase();
		if (topic.startsWith('urn:btih:')) {
			const hash = topic.slice('urn:btih:'.length);
			if (/^[0-9a-f]{40}$/.test(hash)) hashes.add(hash);
			else if (/^[a-z2-7]{32}$/.test(hash)) hashes.add(base32ToHex(hash));
		} else if (topic.startsWith('urn:btmh:1220')) {
			hashes.add(topic.slice('urn:btmh:1220'.length));
		}
	}
	return hashes;
}

function safeDecode(value: string): string {
	try {
		return decodeURIComponent(value.replace(/\+/g, ' '));
	} catch {
		return value;
	}
}

function base32ToHex(text: string): string {
	const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
	let bits = '';
	for (const char of text) bits += alphabet.indexOf(char).toString(2).padStart(5, '0');
	let out = '';
	for (let i = 0; i + 8 <= bits.length; i += 8) {
		out += Number.parseInt(bits.slice(i, i + 8), 2)
			.toString(16)
			.padStart(2, '0');
	}
	return out;
}
