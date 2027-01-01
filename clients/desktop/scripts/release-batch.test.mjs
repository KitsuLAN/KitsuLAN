// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {blake3} from '@noble/hashes/blake3.js';
import {transformSync} from 'esbuild';
import * as batch from '../src/kitsulan/releases/ReleaseBatch.ts';
import * as uploads from '../src/kitsulan/files/KitsunebiUpload.ts';

const digest = async (blob) => blake3(new Uint8Array(await blob.arrayBuffer()));
const hex = async (blob) => Buffer.from(await digest(blob)).toString('hex');
const source = readFileSync(new URL('../src/kitsulan/releases/ReleasePublish.ts', import.meta.url), 'utf8');
const {code} = transformSync(source, {loader: 'ts', format: 'cjs'});
function publisher(release, extra = {}) {
	const deps = {
		ReleaseBatch: batch,
		KitsunebiUpload: {...uploads, ...extra},
		Blake3: {blake3Hex: hex, blake3Hashes: (blobs) => Promise.all(blobs.map(hex))},
		InstanceFiles: {currentLargeAttachmentBytes: () => 100000},
		KitsulanApi: {createKitsulanApi: () => ({release})},
	};
	const mod = {exports: {}};
	new Function('module', 'require', code)(mod, (path) => deps[path.split('/').pop()] ?? {});
	return mod.exports.publishRelease;
}
const file = (path, data) => ({path, file: new Blob([data])});
const input = {
	name: 'demo',
	version: '1',
	notes: '',
	channelId: 1n,
	files: [file('a', 'aa'), file('b', 'bbb'), file('c', 'aa')],
};
const grant = {passport: 'test', uploadUrl: 'http://localhost/v1/ns/test/blob'};
function bitmap(hashes, bits) {
	const prefix = Buffer.from([75, 78, 72, 49, 0, hashes.length / 32]);
	return Buffer.concat([prefix, blake3(Buffer.concat([prefix, hashes])), Buffer.from([bits])]);
}
async function response(body, statuses) {
	const bytes = Buffer.from(await body.arrayBuffer());
	assert.equal(bytes.toString('ascii', 0, 4), 'KNB1');
	assert.equal(bytes.readUInt16BE(4), statuses.length);
	const out = [bytes.subarray(0, 6)];
	let off = 6;
	for (const status of statuses) {
		const hash = bytes.subarray(off, off + 32);
		const end = off + 36 + bytes.readUInt32BE(off + 32);
		assert.deepEqual(new Uint8Array(hash), blake3(bytes.subarray(off + 36, end)));
		out.push(hash, Buffer.from([status >> 8, status & 255, 0, 0, 0, 0]));
		off = end;
	}
	assert.equal(off, bytes.length);
	return Buffer.concat(out);
}
test('batch limits and digest binding', async () => {
	const item = {file: new Blob([new Uint8Array(65536)]), hash: new Uint8Array(32)};
	assert.deepEqual(
		[...batch.batches(Array(33).fill(item), 2097152)].map((b) => b.length),
		[32, 1],
	);
	assert.deepEqual(
		[...batch.batches(Array(129).fill(file('a', 'x')), 2097152)].map((b) => b.length),
		[128, 1],
	);
	const hashes = new Uint8Array(64);
	const reply = bitmap(hashes, 128);
	assert.deepEqual(await batch.presence(hashes, reply, digest), [true, false]);
	hashes[0] = 1;
	await assert.rejects(batch.presence(hashes, reply, digest));
	await assert.rejects(batch.presence(hashes, bitmap(hashes, 1), digest));
});
test('deduplicate bytes, retry only failed positions and preserve all manifest paths', async (t) => {
	const sizes = [],
		progress = [],
		published = [];
	const publish = publisher({
		requestReleaseUpload: async ({sizeBytes, checkHashes}) => {
			sizes.push(sizeBytes);
			return checkHashes ? {...grant, batchLimit: 2097152, presence: bitmap(checkHashes, 0)} : grant;
		},
		publishRelease: async (r) => published.push(r),
	});
	const replies = [[201, 503], [201]];
	t.mock.method(globalThis, 'fetch', async (url, options) => {
		assert.equal(url, 'http://localhost/v1/ns/test/batch/upload');
		assert.equal(options.headers.Authorization, 'Bearer test');
		return new Response(await response(options.body, replies.shift()));
	});
	await publish(input, (n) => progress.push(n));
	assert.deepEqual(sizes, [3n, 5n, 3n]);
	assert.deepEqual(progress, [2, 4, 7]);
	assert.deepEqual(
		published[0].files.map((f) => f.path),
		['a', 'b', 'c'],
	);
	assert.deepEqual(published[0].files[0].blake3, published[0].files[2].blake3);
});
test('older core, older node, existing objects and mixed uploads', async (t) => {
	for (const mode of ['old-core', 'old-node', 'present', 'mixed']) {
		let heads = 0,
			large = 0,
			sent = 0,
			done = 0;
		const publish = publisher(
			{
				requestReleaseUpload: async ({checkHashes}) =>
					checkHashes && mode !== 'old-core'
						? {...grant, batchLimit: 10, presence: bitmap(checkHashes, mode === 'old-node' ? 0 : 192)}
						: grant,
				publishRelease: async () => sent++,
			},
			{
				fileExists: async () => {
					heads++;
					return mode !== 'mixed';
				},
				uploadInParts: async () => large++,
			},
		);
		const files = mode === 'mixed' ? [...input.files, file('large', new Uint8Array(100000))] : input.files;
		const mock = t.mock.method(globalThis, 'fetch', async () => new Response(null, {status: 404}));
		await publish({...input, files}, (n) => (done = n));
		assert.equal(mock.mock.callCount(), mode === 'old-node' ? 1 : 0);
		mock.mock.restore();
		assert.equal(sent, 1);
		assert.equal(heads, mode === 'mixed' ? 1 : mode === 'present' ? 0 : 2);
		assert.equal(large, mode === 'mixed' ? 1 : 0);
		assert.equal(done, mode === 'mixed' ? 100007 : 7);
	}
});
test('denial, quota, corrupt reply and cancellation never publish or fall back', async (t) => {
	for (const status of [403, 507, 422, 503, 200, 0]) {
		let sent = 0,
			heads = 0;
		const publish = publisher(
			{
				requestReleaseUpload: async ({checkHashes}) =>
					checkHashes ? {...grant, batchLimit: 10, presence: bitmap(checkHashes, 0)} : grant,
				publishRelease: async () => sent++,
			},
			{fileExists: async () => heads++},
		);
		const controller = new AbortController();
		const mock = t.mock.method(globalThis, 'fetch', async (_, options) => {
			if (status === 403) return new Response(null, {status});
			if (!status) controller.abort();
			const reply = await response(options.body, [status || 201, status || 201]);
			if (status === 200) reply[6] ^= 1;
			return new Response(reply);
		});
		await assert.rejects(publish(input, () => {}, controller.signal));
		assert.deepEqual([sent, heads, mock.mock.callCount()], [0, 0, status === 503 ? 2 : 1]);
		mock.mock.restore();
	}
});

test('browser download validates release bytes before saving a local blob', async (t) => {
	const {verifiedReleaseBlob, MAX_RELEASE_BLOB} = await import('../src/kitsulan/releases/ReleaseFile.ts');
	const file = {size: 3, blake3: 'a'.repeat(64)};
	let body = 'abc';
	const request = t.mock.method(globalThis, 'fetch', async () => new Response(body));
	const read = (size = file.size) => verifiedReleaseBlob('https://node.example', {...file, size}, async (blob) =>
		(await blob.text()) === 'abc' ? file.blake3 : 'b'.repeat(64),
	);
	await assert.rejects(read(MAX_RELEASE_BLOB + 1));
	assert.equal(request.mock.callCount(), 0);
	assert.equal(await (await read()).text(), 'abc');
	assert.equal(request.mock.calls[0].arguments[1].credentials, 'omit');
	for (body of ['ab', 'abcd', 'bad']) await assert.rejects(read());
});

test('lost upload reply requires a manual retry that skips accepted objects', async (t) => {
	let accepted = false;
	let published = 0;
	const publish = publisher({
		requestReleaseUpload: async ({checkHashes}) =>
			checkHashes ? {...grant, batchLimit: 10, presence: bitmap(checkHashes, accepted ? 192 : 0)} : grant,
		publishRelease: async () => published++,
	});
	const send = t.mock.method(globalThis, 'fetch', async () => {
		accepted = true;
		throw new TypeError('Failed to fetch');
	});
	await assert.rejects(publish(input, () => {}), (e) => e instanceof uploads.KitsunebiRefused && e.status === 0);
	assert.equal(published, 0);
	await publish(input, () => {});
	assert.equal(send.mock.callCount(), 1);
	assert.equal(published, 1);
});
