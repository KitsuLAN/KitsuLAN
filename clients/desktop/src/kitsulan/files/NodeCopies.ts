// SPDX-License-Identifier: AGPL-3.0-or-later
// Копия большого файла на узле Kitsunebi (Ш6г, Р227–Р230). Срок и закреп вложения приходят с
// сообщением ядра (`Attachment.node_until_ms`, `pinned_to_node`), у Fluxer для них полей нет —
// перевод сообщения кладёт их сюда по сообщению и файлу. Есть ли копия сейчас и сколько раздают,
// говорит узел по пропуску в рой (`GET …/blob/{hex}/swarm`): запрос — когда карточка файла на
// экране, ответ помнится минуту.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {ownKitsunebiFile} from '@app/kitsulan/files/AttachmentUrls';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {observable, runInAction} from 'mobx';

export interface NodeCopy {
	/** До какого времени узел держит копию наверняка; 0 — без срока. */
	readonly nodeUntilMs: number;
	readonly pinned: boolean;
}

export interface SwarmStatus {
	readonly onNode: boolean;
	readonly seeders: number;
	readonly leechers: number;
	/** Сервер собирает файл из роя (Ш6д): доля собранного, 0…1; не собирает — null. */
	readonly gathering: number | null;
}

const copies = observable.map<string, NodeCopy>({}, {deep: false});
const statuses = observable.map<string, SwarmStatus>({}, {deep: false});
const fetchedAt = new Map<string, number>();
const passes = new Map<string, Promise<{blobUrl: string; passport: string; expiresAtMs: bigint}>>();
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

function swarmPass(channelId: bigint) {
	const cached = passes.get(channelId.toString());
	if (cached !== undefined) return cached;
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	const pass = api.message.getAttachmentSwarmPass({channelId});
	passes.set(channelId.toString(), pass);
	// Пропуск живёт 30 дней; ошибка или конец срока — спросить заново.
	pass.then(
		(value) => setTimeout(() => passes.delete(channelId.toString()), Number(value.expiresAtMs) - Date.now() - 60_000),
		() => passes.delete(channelId.toString()),
	);
	return pass;
}

/** Состояние роя файла по адресу вложения; спрашивает узел, если ответ старше минуты. */
export function swarmStatusOf(url: string | null): SwarmStatus | undefined {
	const file = url === null ? null : ownKitsunebiFile(url);
	if (file?.channelId == null) return undefined;
	const statusKey = `${file.blobUrl}/${file.hex}`;
	const at = fetchedAt.get(statusKey) ?? 0;
	const ttl = statuses.get(statusKey)?.gathering != null ? GATHERING_TTL_MS : STATUS_TTL_MS;
	if (Date.now() - at > ttl) {
		fetchedAt.set(statusKey, Date.now());
		void swarmPass(file.channelId)
			.then(async (pass) => {
				const status = new URL(`${pass.blobUrl}/${file.hex}/swarm`);
				status.searchParams.set('passport', pass.passport);
				const response = await fetch(status, {credentials: 'omit'});
				if (!response.ok) return;
				const body = (await response.json()) as {
					on_node: boolean;
					seeders: number;
					leechers: number;
					recall?: {progress: number; peers: number} | null;
				};
				runInAction(() =>
					statuses.set(statusKey, {
						onNode: body.on_node,
						seeders: body.seeders,
						leechers: body.leechers,
						// Сбор без единого пира и куска — это ещё ожидание раздающих, а не сбор.
						gathering:
							body.recall != null && (body.recall.progress > 0 || body.recall.peers > 0)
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
	const blake3 = Uint8Array.from(file.hex.match(/../g) ?? [], (byte) => Number.parseInt(byte, 16));
	const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
	await api.message.pinAttachmentToNode({
		channelId: BigInt(channelId),
		messageId: BigInt(messageId),
		blake3,
		pinned,
	});
	// Копия могла вернуться или уйти — спросить узел снова.
	fetchedAt.delete(`${file.blobUrl}/${file.hex}`);
}
