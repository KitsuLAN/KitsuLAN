// SPDX-License-Identifier: AGPL-3.0-or-later
// Адрес файла Kitsunebi (Ш6а): `{узел}/v1/ns/{неймспейс}/blob/{BLAKE3 hex}?passport={билет}&c={канал}`.
// Билет — паспорт `cas:download` на весь неймспейс (Р199); `c` — канал, через который клиент продлевает
// билет у ядра: ядро выдаёт его, только пока человек видит канал. Kitsunebi параметр `c` не читает.

const HEX = /^[0-9a-f]{64}$/u;
const NAMESPACE = /^[a-z0-9:]+$/u;
const DIGITS = /^[0-9]+$/u;

export const PASSPORT_PARAM = 'passport';
export const CHANNEL_PARAM = 'c';

export interface KitsunebiFile {
	/** Адрес неймспейса без `/` в конце: `{узел}/v1/ns/{неймспейс}/blob`. */
	readonly blobUrl: string;
	readonly hex: string;
	/** Канал из `c`; нет его — продлить билет не через что. */
	readonly channelId: bigint | null;
	readonly passport: string | null;
}

const trimSlashes = (url: string): string => url.replace(/\/+$/u, '');

/** Неймспейс вложений канала (`docs/contracts/kitsunebi_passport.md` § 2): сообщества или личного канала. */
export function attachmentNamespace(guildId: bigint, channelId: bigint): string {
	return guildId !== 0n ? `kitsulan:guild:${guildId}` : `kitsulan:direct:${channelId}`;
}

export const namespaceBlobUrl = (filesUrl: string, namespace: string): string =>
	`${trimSlashes(filesUrl)}/v1/ns/${namespace}/blob`;

/** Адрес файла; без билета — тоже адрес: клиент получит билет и допишет его. */
export function kitsunebiFileUrl(blobUrl: string, hex: string, channelId: bigint, passport: string | null): string {
	const channel = `${CHANNEL_PARAM}=${channelId}`;
	return `${blobUrl}/${hex}?${passport === null ? channel : `${PASSPORT_PARAM}=${passport}&${channel}`}`;
}

/**
 * Файл узла `filesUrl` по адресу; адрес другого узла или не того вида — null. Сверка источника
 * обязательна: билет дописывается только к адресам своего узла, чужой адрес его не получит.
 */
export function parseKitsunebiFile(url: string, filesUrl: string): KitsunebiFile | null {
	let parsed: URL;
	let files: URL;
	try {
		parsed = new URL(url);
		files = new URL(filesUrl);
	} catch {
		return null;
	}
	if (parsed.origin !== files.origin || parsed.username !== '' || parsed.password !== '') return null;
	const prefix = `${trimSlashes(files.pathname)}/v1/ns/`;
	if (!parsed.pathname.startsWith(prefix)) return null;
	const [namespace, blob, hex, ...rest] = parsed.pathname.slice(prefix.length).split('/');
	if (rest.length > 0 || blob !== 'blob' || !NAMESPACE.test(namespace) || !HEX.test(hex ?? '')) return null;
	const passports = parsed.searchParams.getAll(PASSPORT_PARAM);
	const channel = parsed.searchParams.getAll(CHANNEL_PARAM);
	if (passports.length > 1 || channel.length > 1) return null;
	return {
		blobUrl: `${files.origin}${prefix}${namespace}/blob`,
		hex,
		channelId: channel.length === 1 && DIGITS.test(channel[0]) ? BigInt(channel[0]) : null,
		passport: passports[0] ?? null,
	};
}

/** Срок паспорта (`exp` из JWT) в миллисекундах; не разобрать — null. Подпись проверяет Kitsunebi. */
export function passportExpiresAtMs(passport: string): number | null {
	const payload = passport.split('.')[1];
	if (!payload) return null;
	try {
		const json: unknown = JSON.parse(atob(payload.replace(/-/gu, '+').replace(/_/gu, '/')));
		const exp = (json as {exp?: unknown} | null)?.exp;
		return typeof exp === 'number' && Number.isFinite(exp) ? exp * 1000 : null;
	} catch {
		return null;
	}
}
