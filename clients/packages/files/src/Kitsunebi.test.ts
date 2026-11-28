// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, test} from 'vitest';
import {AttachmentTickets} from './AttachmentTickets';
import {
	attachmentNamespace,
	kitsunebiFileUrl,
	namespaceBlobUrl,
	parseKitsunebiFile,
	passportExpiresAtMs,
} from './KitsunebiUrl';

const FILES = 'https://files.example:8443/kitsunebi/';
const HEX = 'ab'.repeat(32);
const jwt = (claims: object): string => `e30.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.sig`;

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
			passport,
		});
		const bare = kitsunebiFileUrl(blob, HEX, 12n, null);
		expect(bare).toBe(`${blob}/${HEX}?c=12`);
		expect(parseKitsunebiFile(`${bare}&width=640&format=webp`, FILES)?.passport).toBeNull();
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
});

describe('tickets', () => {
	const HOUR = 3_600_000;
	const ticket = (namespace: string, expiresAtMs: number) => ({
		blobUrl: namespaceBlobUrl(FILES, namespace),
		passport: jwt({exp: expiresAtMs / 1000}),
		expiresAtMs,
	});

	const never = () => Promise.reject(new Error('ядро не спрашивали'));

	test('one ticket serves the whole community; direct channels have their own', () => {
		const tickets = new AttachmentTickets(() => FILES, HOUR, never);
		const guild = ticket('kitsulan:guild:7', 24 * HOUR);
		tickets.observe(7n, 1n, guild);
		expect(tickets.current(7n, 2n, 0)).toBe(guild);
		expect(tickets.fileUrl(7n, 2n, HEX, 0)).toBe(kitsunebiFileUrl(guild.blobUrl, HEX, 2n, guild.passport));
		expect(tickets.current(0n, 2n, 0)).toBeUndefined();
	});

	test('a ticket near its end is renewed but still used meanwhile; an expired one is not', () => {
		const tickets = new AttachmentTickets(() => FILES, HOUR, never);
		const old = ticket('kitsulan:direct:5', 10 * HOUR);
		tickets.observe(0n, 5n, old);
		expect(tickets.current(0n, 5n, 9.5 * HOUR)).toBeUndefined();
		expect(tickets.fileUrl(0n, 5n, HEX, 9.5 * HOUR)).toContain(old.passport);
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
		expect(tickets.missing(7n, 1n)).toBe(false);
	});

	test('the core is asked once per namespace; a refusal gives no ticket and is asked again later', async () => {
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

		expect(await Promise.all([tickets.ensure(7n, 1n), tickets.ensure(7n, 2n)])).toEqual([null, null]);
		expect(asked).toEqual([1n]);
		expect(tickets.missing(7n, 1n)).toBe(true);

		refuse = false;
		const [a, b] = await Promise.all([tickets.ensure(7n, 1n), tickets.ensure(7n, 2n)]);
		expect(a).toBe(b);
		expect(asked).toEqual([1n, 1n]);
		expect(tickets.missing(7n, 3n)).toBe(false);
		expect(await tickets.ensure(7n, 3n)).toBe(a);
		expect(asked).toHaveLength(2);
	});
});
