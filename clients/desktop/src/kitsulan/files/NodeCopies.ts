// SPDX-License-Identifier: AGPL-3.0-or-later
// Копия большого файла на узле Kitsunebi (Ш6г, Р227–Р230). Срок и закреп вложения приходят с
// сообщением ядра (`Attachment.node_until_ms`, `pinned_to_node`), у Fluxer для них полей нет —
// перевод сообщения кладёт их сюда по сообщению и файлу. Есть ли копия сейчас и сколько раздают,
// говорит узел по пропуску в рой (`GET …/blob/{hex}/swarm`): запрос — когда карточка файла на
// экране, ответ помнится минуту.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {ownKitsunebiFile} from '@app/kitsulan/files/AttachmentUrls';
import {bytesOfHex} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {observable, runInAction} from 'mobx';

export interface NodeCopy {
	/** До какого времени узел держит копию наверняка; 0 — без срока. */
	readonly nodeUntilMs: number;
	readonly pinned: boolean;
}

export interface SwarmStatus {
	readonly onNode: boolean;
	/** Раздающие содержимое в сообществе, включая другие имена. */
	readonly seeders: number;
	/** Только этот .torrent. Старые узлы не возвращают разбивку по именам. */
	readonly torrentSeeders: number | null;
	readonly leechers: number;
	/** Сервер собирает файл из роя (Ш6д): доля собранного, 0…1; не собирает — null. */
	readonly gathering: number | null;
}

const copies = observable.map<string, NodeCopy>({}, {deep: false});
const statuses = observable.map<string, SwarmStatus>({}, {deep: false});
const fetchedAt = new Map<string, number>();
const STATUS_TTL_MS = 60_000;
// Пока сервер собирает файл из роя, ход сбора спрашивается чаще.
const GATHERING_TTL_MS = 3_000;

const key = (messageId: string, hex: string): string => `${messageId}:${hex}`;

/** Срок и закреп большого вложения — из перевода сообщения ядра. */
export function rememberNodeCopy(messageId: string, hex: string, copy: NodeCopy): void {
	const current = copies.get(key(messageId, hex));
	if (current?.nodeUntilMs === copy.nodeUntilMs && current.pinned === copy.pinned) return;
	runInAction(() => copies.set(key(messageId, hex), copy));
}

/** Срок и закреп вложения сообщения; не большое — undefined. */
export function nodeCopyOf(messageId: string, url: string | null): NodeCopy | undefined {
	const file = url === null ? null : ownKitsunebiFile(url);
	return file === null ? undefined : copies.get(key(messageId, file.hex));
}

/** Узел может уже не держать копию: срок вышел, закрепа нет. Без копии плеера нет — только файл. */
export const mayBeOffNode = (copy: NodeCopy, now = Date.now()): boolean =>
	!copy.pinned && copy.nodeUntilMs > 0 && copy.nodeUntilMs <= now;

/** Состояние роя файла по адресу вложения; спрашивает узел, если ответ старше минуты. */
export function swarmStatusOf(url: string | null, filename: string): SwarmStatus | undefined {
	const file = url === null ? null : ownKitsunebiFile(url);
	if (file?.channelId == null) return undefined;
	const statusKey = `${file.blobUrl}/${file.hex}#${filename}`;
	const at = fetchedAt.get(statusKey) ?? 0;
	const ttl = statuses.get(statusKey)?.gathering != null ? GATHERING_TTL_MS : STATUS_TTL_MS;
	if (Date.now() - at > ttl) {
		fetchedAt.set(statusKey, Date.now());
		const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
		void api.message
			.getAttachmentSwarmPass({channelId: file.channelId, blake3: bytesOfHex(file.hex), downloadOnly: true})
			.then(async (pass) => {
				const response = await fetch(`${pass.blobUrl}/${file.hex}/swarm`, {
					headers: {'Kitsunebi-Passport': pass.passport, 'Kitsunebi-Torrent-Name': encodeURIComponent(filename)},
					credentials: 'omit',
				});
				if (!response.ok) return;
				const body = (await response.json()) as {
					on_node: boolean;
					seeders: number;
					torrent?: {seeders: number};
					leechers: number;
					recall?: {progress: number} | null;
				};
				runInAction(() =>
					statuses.set(statusKey, {
						onNode: body.on_node,
						seeders: body.seeders,
						torrentSeeders: body.torrent?.seeders ?? null,
						leechers: body.leechers,
						// Сбор без единого пира и куска — это ещё ожидание раздающих, а не сбор.
						gathering:
							body.recall != null && body.recall.progress > 0
								? body.recall.progress
								: null,
					}),
				);
			})
			.catch((error: unknown) => console.warn('[kitsulan] нет состояния роя', error));
	}
	return statuses.get(statusKey);
}

/** Закрепить вложение на узле или открепить (Р229) — администратору инстанса. */
export async function pinToNode(channelId: string, messageId: string, url: string, pinned: boolean): Promise<void> {
	const file = ownKitsunebiFile(url);
	if (file === null) throw new Error('не файл узла инстанса');
	const blake3 = bytesOfHex(file.hex);
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	await api.message.pinAttachmentToNode({
		channelId: BigInt(channelId),
		messageId: BigInt(messageId),
		blake3,
		pinned,
	});
	// Копия могла вернуться или уйти — спросить узел снова.
	const prefix = `${file.blobUrl}/${file.hex}#`;
	for (const entry of fetchedAt.keys()) {
		if (entry.startsWith(prefix)) fetchedAt.delete(entry);
	}
}
