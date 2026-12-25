// SPDX-License-Identifier: AGPL-3.0-or-later
// Короткий ключ узла Kitsunebi (Р366): паспорт, обменянный у узла на 64 символа для адресов — `?key=`
// у файла и `.torrent`, `/swarm/{ключ}/…` у трекера. Паспорт в адресе — сотни символов, постквантовый
// будет больше килобайта. Обмен — `POST {узел}/v1/ns/{неймспейс}/key`, паспорт — в заголовке; ключ
// живёт столько же, сколько паспорт, и продлевается вместе с ним. Устройство ключа —
// `docs/contracts/kitsunebi_passport.md`; клиент читает из него только версию и срок.

export const KEY_PARAM = 'key';

const KEY = /^[A-Za-z0-9_-]{64}$/u;
const VERSION = 1;
const EXCHANGE_TIMEOUT_MS = 5_000;

/** Похоже ли на ключ узла, а не на паспорт: у JWT есть точки и он длиннее. */
export const isNodeKey = (pass: string): boolean => KEY.test(pass);

/** Срок ключа (байты 3–6, u32 big-endian, секунды) в миллисекундах, 0 — до отзыва; не ключ или другая версия — null. */
export function nodeKeyExpiresAtMs(key: string): number | null {
	if (!isNodeKey(key)) return null;
	// 12 символов base64url — первые 9 байтов.
	const head = atob(key.slice(0, 12).replace(/-/gu, '+').replace(/_/gu, '/'));
	const byte = (i: number): number => head.charCodeAt(i);
	if (byte(0) !== VERSION) return null;
	return (byte(3) * 2 ** 24 + byte(4) * 2 ** 16 + byte(5) * 2 ** 8 + byte(6)) * 1000;
}

export interface NodeKey {
	readonly key: string;
	readonly expiresAtMs: number;
}

/**
 * Обменять паспорт `cas:download` или `cas:swarm4` на ключ узла. `blobUrl` — адрес неймспейса
 * `{узел}/v1/ns/{неймспейс}/blob`. Узел ключа не дал (до Р366, недоступен, отказал) — null.
 */
export async function exchangeNodeKey(
	blobUrl: string,
	passport: string,
	fetchImpl: typeof fetch = (input, init) => fetch(input, init),
): Promise<NodeKey | null> {
	if (!blobUrl.endsWith('/blob')) return null;
	try {
		const response = await fetchImpl(`${blobUrl.slice(0, -'/blob'.length)}/key`, {
			method: 'POST',
			headers: {'Kitsunebi-Passport': passport},
			credentials: 'omit',
			signal: AbortSignal.timeout(EXCHANGE_TIMEOUT_MS),
		});
		if (!response.ok) return null;
		const key = ((await response.json()) as {key?: unknown} | null)?.key;
		if (typeof key !== 'string') return null;
		const expiresAtMs = nodeKeyExpiresAtMs(key);
		return expiresAtMs === null ? null : {key, expiresAtMs};
	} catch {
		return null;
	}
}

/** Пропуск для адресов: ключ узла, а узел ключа не дал — сам паспорт (узел принимает и его). */
export async function addressPass(blobUrl: string, passport: string, fetchImpl?: typeof fetch): Promise<string> {
	return (await exchangeNodeKey(blobUrl, passport, fetchImpl))?.key ?? passport;
}

/** Персональный экспорт требует непрозрачный ключ. JWT содержит данные участника. */
export async function swarmExportKey(blobUrl: string, passport: string, fetchImpl?: typeof fetch): Promise<string> {
	const key = await exchangeNodeKey(blobUrl, passport, fetchImpl);
	if (!key) throw new Error('Не удалось получить ключ раздачи');
	return key.key;
}
