// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, test} from 'vitest';
import {AttachmentTickets} from './AttachmentTickets';
import {
	attachmentNamespace,
	isPassParam,
	kitsunebiFileUrl,
	namespaceBlobUrl,
	parseKitsunebiFile,
	passExpiresAtMs,
	passportExpiresAtMs,
} from './KitsunebiUrl';
import {addressPass, exchangeNodeKey, isNodeKey, nodeKeyExpiresAtMs, swarmExportKey} from './NodeKey';

const FILES = 'https://files.example:8443/kitsunebi/';
const HEX = 'ab'.repeat(32);
const jwt = (claims: object): string => `e30.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.sig`;

/** Ключ узла по устройству из контракта: версия, действие, файл, срок, человек, HMAC (здесь — нули). */
function nodeKey(expSeconds: number, version = 1): string {
	const bytes = Buffer.alloc(48);
	bytes[0] = version;
	bytes[1] = 1;
	bytes.writeUInt32BE(expSeconds, 3);
	bytes[7] = 3;
	bytes.writeBigUInt64BE(42n, 8);
	return bytes.toString('base64url');
}

describe('addresses', () => {
	test('namespaces follow the contract', () => {
		expect(attachmentNamespace(7n, 9n)).toBe('kitsulan:guild:7');
		expect(attachmentNamespace(0n, 9n)).toBe('kitsulan:direct:9');
		expect(namespaceBlobUrl(FILES, 'kitsulan:guild:7')).toBe('https://files.example:8443/kitsunebi/v1/ns/kitsulan:guild:7/blob');
	});

	test('a file address round-trips, with and without a ticket', () => {
		const blob = namespaceBlobUrl(FILES, 'kitsulan:guild:7');
		const passport = jwt({exp: 100});
		expect(parseKitsunebiFile(kitsunebiFileUrl(blob, HEX, 12n, passport), FILES)).toEqual({
			blobUrl: blob,
			hex: HEX,
			channelId: 12n,
			pass: passport,
		});
		const bare = kitsunebiFileUrl(blob, HEX, 12n, null);
		expect(bare).toBe(`${blob}/${HEX}?c=12`);
		expect(parseKitsunebiFile(`${bare}&width=640&format=webp`, FILES)?.pass).toBeNull();
	});

	test('a node key goes into `key`, a passport into `passport`; both parse back as the pass', () => {
		const blob = namespaceBlobUrl(FILES, 'kitsulan:guild:7');
		const key = nodeKey(1_800_000_000);
		const url = kitsunebiFileUrl(blob, HEX, 12n, key);
		expect(url).toBe(`${blob}/${HEX}?key=${key}&c=12`);
		expect(parseKitsunebiFile(url, FILES)?.pass).toBe(key);
		expect(parseKitsunebiFile(`${url}&passport=${jwt({exp: 1})}`, FILES)).toBeNull();
		expect(['key', 'passport', 'c', 'width'].map(isPassParam)).toEqual([true, true, false, false]);
	});

	test('addresses of another node or of another shape are not ours', () => {
		const path = `/kitsunebi/v1/ns/kitsulan:guild:7/blob/${HEX}`;
		for (const url of [
			`https://evil.example:8443${path}`,
			`https://files.example${path}`,
			`https://user:pw@files.example:8443${path}`,
			`https://files.example:8443/v1/ns/kitsulan:guild:7/blob/${HEX}`,
			`https://files.example:8443${path}/ref`,
			`https://files.example:8443/kitsunebi/v1/ns/kitsulan:guild:7/blob/${HEX.toUpperCase()}`,
			`https://files.example:8443/kitsunebi/v1/ns/kitsulan%3Aguild%3A7/blob/${HEX}`,
			`https://files.example:8443${path}?passport=a&passport=b`,
			'not a url',
		]) {
			expect(parseKitsunebiFile(url, FILES), url).toBeNull();
		}
		expect(parseKitsunebiFile(`https://files.example:8443${path}?c=x`, FILES)?.channelId).toBeNull();
	});

	test('the passport expiry is read from the JWT', () => {
		expect(passportExpiresAtMs(jwt({exp: 1_800_000_000, sub: 'ёж'}))).toBe(1_800_000_000_000);
		expect(passportExpiresAtMs(jwt({sub: '1'}))).toBeNull();
		expect(passportExpiresAtMs('garbage')).toBeNull();
		expect(passportExpiresAtMs('a.!!!.c')).toBeNull();
	});

	test('the node key expiry is read from bytes 3–6; another version or shape is not a key', () => {
		const key = nodeKey(0xfedcba98);
		expect(isNodeKey(key)).toBe(true);
		expect(nodeKeyExpiresAtMs(key)).toBe(0xfedcba98 * 1000);
		expect(passExpiresAtMs(key)).toBe(0xfedcba98 * 1000);
		expect(passExpiresAtMs(jwt({exp: 100}))).toBe(100_000);
		expect(nodeKeyExpiresAtMs(nodeKey(100, 2))).toBeNull();
		expect(nodeKeyExpiresAtMs(`${key.slice(0, 63)}.`)).toBeNull();
		expect(nodeKeyExpiresAtMs(key.slice(1))).toBeNull();
	});
});

describe('node key exchange', () => {
	const BLOB = namespaceBlobUrl(FILES, 'kitsulan:guild:7');
	const PASSPORT = jwt({exp: 1_800_000_000});

	function node(answer: () => Response) {
		const calls: Array<{url: string; init: RequestInit | undefined}> = [];
		const fetchImpl = (async (input: Parameters<typeof fetch>[0], init?: RequestInit) => {
			calls.push({url: String(input), init});
			return answer();
		}) as typeof fetch;
		return {calls, fetchImpl};
	}

	test('the passport goes in a header to the namespace key route; the key comes back with its expiry', async () => {
		const key = nodeKey(1_800_000_000);
		const {calls, fetchImpl} = node(() => Response.json({key, expires_at: 1_800_000_000}));
		expect(await exchangeNodeKey(BLOB, PASSPORT, fetchImpl)).toEqual({key, expiresAtMs: 1_800_000_000_000});
		expect(calls).toHaveLength(1);
		expect(await swarmExportKey(BLOB, PASSPORT, fetchImpl)).toBe(key);
		expect(calls[0].url).toBe('https://files.example:8443/kitsunebi/v1/ns/kitsulan:guild:7/key');
		expect(calls[0].init?.method).toBe('POST');
		expect(calls[0].init?.headers).toEqual({'Kitsunebi-Passport': PASSPORT});
		expect(calls[0].init?.credentials).toBe('omit');
	});

	test('no key from the node (old node, refusal, garbage, no network) keeps the passport', async () => {
		const answers: Array<() => Response> = [
			() => new Response('', {status: 404}),
			() => Response.json({error: 'key_unsupported'}, {status: 400}),
			() => Response.json({key: 'short'}),
			() => new Response('not json'),
			() => {
				throw new TypeError('сети нет');
			},
		];
		for (const answer of answers) {
			const {fetchImpl} = node(answer);
			expect(await exchangeNodeKey(BLOB, PASSPORT, fetchImpl)).toBeNull();
			expect(await addressPass(BLOB, PASSPORT, fetchImpl)).toBe(PASSPORT);
			await expect(swarmExportKey(BLOB, PASSPORT, fetchImpl)).rejects.toThrow();
		}
		const {calls, fetchImpl} = node(() => Response.json({key: nodeKey(1)}));
		expect(await exchangeNodeKey(`${FILES}v1/ns/kitsulan:guild:7`, PASSPORT, fetchImpl)).toBeNull();
		expect(calls).toHaveLength(0);
	});
});

describe('tickets', () => {
	const HOUR = 3_600_000;
	const ticket = (namespace: string, expiresAtMs: number) => ({
		blobUrl: namespaceBlobUrl(FILES, namespace),
		pass: jwt({exp: expiresAtMs / 1000}),
		expiresAtMs,
	});

	const never = () => Promise.reject(new Error('ядро не спрашивали'));

	test('tickets are scoped to a channel and hash; direct channels have their own', () => {
		const tickets = new AttachmentTickets(() => FILES, HOUR, never);
		const guild = ticket('kitsulan:guild:7', 24 * HOUR);
		tickets.observe(7n, 1n, guild, HEX);
		expect(tickets.current(7n, 2n, 0, HEX)).toBeUndefined();
		expect(tickets.current(7n, 1n, 0, '0'.repeat(64))).toBeUndefined();
		expect(tickets.current(7n, 1n, 0, HEX)).toBe(guild);
		expect(tickets.fileUrl(7n, 1n, HEX, 0)).toBe(kitsunebiFileUrl(guild.blobUrl, HEX, 1n, guild.pass));
		expect(tickets.current(0n, 2n, 0)).toBeUndefined();
	});

	test('group DM tickets do not authorize a different file or another group', () => {
		const tickets = new AttachmentTickets(() => FILES, HOUR, never, Date.now, () => true);
		const grant = ticket('kitsulan:direct:5', 24 * HOUR);
		tickets.observe(0n, 5n, grant, HEX);
		expect(tickets.current(0n, 5n, 0, HEX)).toBe(grant);
		expect(tickets.current(0n, 5n, 0, '0'.repeat(64))).toBeUndefined();
		expect(tickets.current(0n, 6n, 0, HEX)).toBeUndefined();
	});

	test('a ticket near its end is renewed but still used meanwhile; an expired one is not', () => {
		const tickets = new AttachmentTickets(() => FILES, HOUR, never);
		const old = ticket('kitsulan:direct:5', 10 * HOUR);
		tickets.observe(0n, 5n, old);
		expect(tickets.current(0n, 5n, 9.5 * HOUR)).toBeUndefined();
		expect(tickets.fileUrl(0n, 5n, HEX, 9.5 * HOUR)).toContain(old.pass);
		expect(tickets.fileUrl(0n, 5n, HEX, 10 * HOUR)).toBe(`${old.blobUrl}/${HEX}?c=5`);

		// Запоздалый ответ со старым билетом новый не вытесняет.
		const fresh = ticket('kitsulan:direct:5', 30 * HOUR);
		tickets.observe(0n, 5n, fresh);
		tickets.observe(0n, 5n, old);
		expect(tickets.current(0n, 5n, 10 * HOUR)).toBe(fresh);
	});

	test('without a Kitsunebi node there are no addresses', () => {
		const tickets = new AttachmentTickets(() => null, HOUR, never);
		expect(tickets.fileUrl(7n, 1n, HEX, 0)).toBeNull();
		expect(tickets.missing(7n, 1n, HEX)).toBe(false);
	});

	test('the core is asked once per file; a refusal gives no ticket and is asked again later', async () => {
		const asked: Array<bigint> = [];
		let refuse = true;
		const tickets = new AttachmentTickets(
			() => FILES,
			HOUR,
			async (guildId, channelId) => {
				asked.push(channelId);
				if (refuse) throw new Error('нет доступа');
				return ticket(guildId !== 0n ? `kitsulan:guild:${guildId}` : `kitsulan:direct:${channelId}`, 24 * HOUR);
			},
			() => 0,
		);

		expect(await Promise.all([tickets.ensure(7n, 1n, HEX), tickets.ensure(7n, 1n, HEX)])).toEqual([null, null]);
		expect(asked).toEqual([1n]);
		expect(tickets.missing(7n, 1n, HEX)).toBe(true);

		refuse = false;
		const [a, b] = await Promise.all([tickets.ensure(7n, 1n, HEX), tickets.ensure(7n, 1n, HEX)]);
		expect(a).toBe(b);
		expect(asked).toEqual([1n, 1n]);
		expect(tickets.missing(7n, 1n, HEX)).toBe(false);
		expect(await tickets.ensure(7n, 1n, HEX)).toBe(a);
		expect(asked).toHaveLength(2);
	});
});
