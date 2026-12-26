// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {transformSync} from 'esbuild';
import {createElement} from 'react';
import {renderToStaticMarkup} from 'react-dom/server';
import * as jsx from 'react/jsx-runtime';

function load(file, dependencies = {}, extra = '') {
	const source = readFileSync(new URL('../src/' + file, import.meta.url), 'utf8');
	const {code} = transformSync(source + extra, {loader: file.endsWith('.tsx') ? 'tsx' : 'ts', jsx: 'automatic', format: 'cjs'});
	const mod = {};
	new Function('module', 'require', code)(mod, (path) => dependencies[path.split('/').pop()] ?? {});
	return mod.exports;
}

const channel = 'features/channel/components/';
const utils = load(channel + 'MessageAttachmentUtils.ts');
const shared = load(channel + 'embeds/channel_embed/ChannelEmbedShared.ts', {AppLogger: {Logger: class {}}});
const {embeds} = load('kitsulan/gateway/translate/Message.ts', {
	message_pb: {EmbedKind: {ARTICLE: 1, IMAGE: 2}},
	ChannelConstants: {
		MessageEmbedTypes: {ARTICLE: 'article', LINK: 'link'},
		MessageAttachmentFlags: {MEDIA_UNVERIFIED: 8},
		EmbedMediaFlags: {CONTAINS_EXPLICIT_MEDIA: 2},
	},
}, '\nexport {embeds};');
const known = {attachmentUrl: (_, channelId, hash) => `https://files.test/${channelId}/${hash}`};
const makeCard = (index, url = 'https://social.test/post') => ({
	kind: 1, url, title: index ? '' : 'Gallery', description: '', siteName: '',
	image: {blake3: Uint8Array.of(index), width: 120, height: 80, mimeType: 'image/webp',
		thumbhash: new Uint8Array(), sensitive: index === 10, mediaCheck: index === 10 ? 'unverified' : ''},
});
function grid(attachments) {
	const tiles = [];
	const {AttachmentLayoutGrid} = load(channel + 'embeds/attachments/AttachmentLayoutGrid.tsx', {
		'jsx-runtime': jsx,
		'mobx-react-lite': {observer: (component) => component},
		MediaDimensionConfig: {getMosaicMediaDimensions: () => ({maxWidth: 400})},
		MessageAttachmentUtils: utils,
		AttachmentGridItem: {AttachmentGridItem(props) {tiles.push(props); return null}},
	});
	renderToStaticMarkup(createElement(AttachmentLayoutGrid, {attachments}));
	return tiles;
}

for (const count of [1, 10, 11, 20, 21]) {
	test(`social preview with ${count} images keeps ordered viewer items and a single overflow counter`, () => {
		const cards = Array.from({length: count}, (_, i) => makeCard(i));
		const embedList = embeds({channelId: 7}, cards, known);
		const images = shared.collectGalleryImages({embedIndex: 0, embedList});
		assert.equal(images.length, Math.min(20, count));
		assert.deepEqual(images.map((m) => parseInt(m.content_hash, 16)), cards.slice(0, 20).map((_, i) => i));
		assert.ok(images.every((m) => m.proxy_url.startsWith('https://files.test/7/')));
		if (count === 1) return;
		const attachments = shared.buildGalleryAttachments(images, embedList[0], 0);
		assert.ok(attachments.every(utils.isMediaAttachment));
		const tiles = grid(attachments);
		assert.equal(tiles.length, 10);
		assert.deepEqual(tiles.map((tile) => tile.overflowCount ?? 0), [...Array(9).fill(0), images.length - 10]);
		assert.ok(tiles.every((tile) => tile.mediaAttachments === attachments));
		if (count > 10) {
			assert.equal(attachments[10].nsfw, true);
			assert.equal(attachments[10].flags, 10);
		}
	});
}

test('repeated hashes, other URLs, suppressed previews and unavailable files', () => {
	const cards = [makeCard(0), makeCard(0), makeCard(1), makeCard(2, 'https://social.test/other')];
	const embedList = embeds({}, cards, known);
	assert.equal(shared.collectGalleryImages({embedList, embedIndex: 0}).length, 2);
	assert.equal(shared.isDuplicateEmbedAtIndex(1, embedList), true);
	assert.equal(shared.collectGalleryImages({embedList, embedIndex: 3}).length, 1);
	assert.deepEqual(embeds({embedsSuppressed: true}, cards, known), []);
	const denied = embeds({}, cards, {attachmentUrl: () => null});
	assert.deepEqual(shared.collectGalleryImages({embedList: denied, embedIndex: 0}), []);
});

test('short titles do not shrink gallery tiles, single previews keep their intrinsic width', async () => {
	const React = await import('react');
	const empty = () => null;
	const {RichEmbed} = load(channel + 'embeds/channel_embed/RichEmbed.tsx', {
		react: React,
		'jsx-runtime': jsx,
		'mobx-react-lite': {observer: (component) => component},
		clsx: {clsx: () => ''},
		ChannelConstants: {MessageEmbedTypes: {ARTICLE: 'article'}},
		ChannelEmbedShared: {...shared, getBorderColor: () => 'black', useFreshGalleryImages: (items) => items},
		RemFromPx: {remFromPx: (px) => px / 16 + 'rem'},
		EmbedRenderUtils: {embedAllowsMarkdown: () => false, formatResponsiveEmbedWidth: () => 'min(100%, 27rem)'},
		EmbedParts: new Proxy({}, {get: () => empty}),
		EmbedMediaRenderer: {EmbedMediaRenderer: empty},
		AttachmentMosaic: {AttachmentMosaic: empty},
	});
	const render = (count) => {
		const items = embeds({}, Array.from({length: count}, (_, i) => makeCard(i)), known);
		return renderToStaticMarkup(createElement(RichEmbed, {message: {embeds: items}, embed: items[0], embedIndex: 0}));
	};
	assert.match(render(20), /inline-size:27rem/);
	assert.doesNotMatch(render(1), /inline-size:/);
});
