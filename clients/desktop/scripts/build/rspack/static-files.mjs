// SPDX-License-Identifier: AGPL-3.0-or-later

import {createHash} from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {HtmlRspackPlugin, sources} from '@rspack/core';
import sharp from 'sharp';

const FONT_LICENSE_FILES = [
	{source: 'NOTICE.md', asset: 'assets/fonts-NOTICE.txt'},
	{source: 'LICENSE-IBM-PLEX.txt', asset: 'assets/fonts-LICENSE-IBM-PLEX.txt'},
	{source: 'LICENSE-NOTO-SANS-BENGALI.txt', asset: 'assets/fonts-LICENSE-NOTO-SANS-BENGALI.txt'},
];

const WASM_LICENSE_FILES = [
	{source: 'libfluxcore/NOTICE.md', asset: 'assets/libfluxcore-NOTICE.txt'},
	{source: 'libfluxcore/LICENSE-ZSTD.txt', asset: 'assets/libfluxcore-LICENSE-ZSTD.txt'},
	{source: 'libfluxcore/LICENSE-ZSTD-SYS.txt', asset: 'assets/libfluxcore-LICENSE-ZSTD-SYS.txt'},
	{source: 'libfluxcore/LICENSE-ZSTD-RS.txt', asset: 'assets/libfluxcore-LICENSE-ZSTD-RS.txt'},
	{source: 'libfluxwebp/NOTICE.md', asset: 'assets/libfluxwebp-NOTICE.txt'},
	{source: 'libfluxwebp/LICENSE-LIBWEBP.txt', asset: 'assets/libfluxwebp-LICENSE-LIBWEBP.txt'},
	{source: 'libfluxwebp/PATENTS-LIBWEBP.txt', asset: 'assets/libfluxwebp-PATENTS-LIBWEBP.txt'},
	{source: 'libfluxwebp/LICENSE-LIBWEBP-SYS.txt', asset: 'assets/libfluxwebp-LICENSE-LIBWEBP-SYS.txt'},
	{source: 'libfluxwebp/simd/LICENSE', asset: 'assets/libfluxwebp-LICENSE-EMSCRIPTEN.txt'},
];

function resolveStaticCdnEndpoint(staticCdnEndpoint) {
	const value = staticCdnEndpoint?.trim().replace(/\/+$/, '');
	return value ? value + '/web' : '/assets/kitsulan';
}

function generateManifest(staticCdnEndpoint) {
	const cdn = resolveStaticCdnEndpoint(staticCdnEndpoint);
	const manifest = {
		name: 'KitsuLAN',
		short_name: 'KitsuLAN',
		description: 'KitsuLAN — свой сервер для общения с друзьями и сообществами: гильдии, каналы, голос.',
		id: '/',
		start_url: '/app',
		display: 'standalone',
		orientation: 'portrait-primary',
		theme_color: '#1a181e',
		background_color: '#1a181e',
		categories: ['social', 'communication'],
		lang: 'en',
		scope: '/',
		scope_extensions: [],
		icons: [
			{
				src: `${cdn}/android-chrome-192x192.png`,
				sizes: '192x192',
				type: 'image/png',
				purpose: 'maskable any',
			},
			{
				src: `${cdn}/android-chrome-512x512.png`,
				sizes: '512x512',
				type: 'image/png',
				purpose: 'maskable any',
			},
			{
				src: `${cdn}/apple-touch-icon.png`,
				sizes: '180x180',
				type: 'image/png',
			},
			{
				src: `${cdn}/favicon-32x32.png`,
				sizes: '32x32',
				type: 'image/png',
			},
			{
				src: `${cdn}/favicon-16x16.png`,
				sizes: '16x16',
				type: 'image/png',
			},
		],
	};

	return JSON.stringify(manifest, null, 2);
}

function generateBrowserConfig(staticCdnEndpoint) {
	const cdn = resolveStaticCdnEndpoint(staticCdnEndpoint);
	return `<?xml version="1.0" encoding="utf-8"?>
<browserconfig>
  <msapplication>
    <tile>
      <square150x150logo src="${cdn}/mstile-150x150.png"/>
      <TileColor>#1a181e</TileColor>
    </tile>
  </msapplication>
</browserconfig>`;
}

function generateRobotsTxt() {
	return 'User-agent: *\nAllow: /\n';
}

class StaticFilesPlugin {
	constructor(options = {}) {
		this.staticCdnEndpoint = options.staticCdnEndpoint;
		this.fontsDir = options.fontsDir;
		this.wasmCratesDir = options.wasmCratesDir;
	}

	emitLicenseFiles(compilation, dir, files, subject) {
		const assetNames = new Map();
		if (!dir) {
			return assetNames;
		}
		for (const {source, asset} of files) {
			const sourcePath = path.join(dir, source);
			compilation.fileDependencies.add(sourcePath);
			if (!fs.existsSync(sourcePath)) {
				throw new Error(
					`StaticFilesPlugin: ${sourcePath} is missing. The bundled ${subject} may not be redistributed without it.`,
				);
			}
			const content = fs.readFileSync(sourcePath);
			const extension = path.extname(asset);
			const hash = createHash('sha256').update(content).digest('hex').slice(0, 16);
			const name = `${asset.slice(0, -extension.length)}.${hash}${extension}`;
			compilation.emitAsset(name, new sources.RawSource(content));
			assetNames.set(source, name);
		}
		return assetNames;
	}

	apply(compiler) {
		compiler.hooks.thisCompilation.tap('StaticFilesPlugin', (compilation) => {
			let fontNoticeAsset;
			HtmlRspackPlugin.getCompilationHooks(compilation).alterAssetTagGroups.tap('StaticFilesPlugin', (data) => {
				if (fontNoticeAsset) {
					data.headTags.push({
						tagName: 'link',
						voidTag: true,
						attributes: {rel: 'license', href: `${data.publicPath}${fontNoticeAsset}`},
					});
				}
				return data;
			});
			compilation.hooks.processAssets.tapPromise(
				{
					name: 'StaticFilesPlugin',
					stage: compilation.PROCESS_ASSETS_STAGE_ADDITIONAL,
				},
				async () => {
					const logo = new URL('../../../src/media/images/kitsulan-logo-color.svg', import.meta.url);
					const source = fs.readFileSync(logo);
					for (const [file, size] of [
						['favicon-16x16', 16],
						['favicon-32x32', 32],
						['mstile-150x150', 150],
						['apple-touch-icon', 180],
						['android-chrome-192x192', 192],
						['android-chrome-512x512', 512],
					]) {
						const icon = await sharp(source).resize(size).png().toBuffer();
						compilation.emitAsset(`assets/kitsulan/${file}.png`, new sources.RawSource(icon));
					}
					compilation.emitAsset('manifest.json', new sources.RawSource(generateManifest(this.staticCdnEndpoint)));
					compilation.emitAsset(
						'browserconfig.xml',
						new sources.RawSource(generateBrowserConfig(this.staticCdnEndpoint)),
					);
					compilation.emitAsset('robots.txt', new sources.RawSource(generateRobotsTxt()));
					fontNoticeAsset = this.emitLicenseFiles(compilation, this.fontsDir, FONT_LICENSE_FILES, 'fonts').get(
						'NOTICE.md',
					);
					this.emitLicenseFiles(compilation, this.wasmCratesDir, WASM_LICENSE_FILES, 'WebAssembly modules');
				},
			);
		});
	}
}

export function staticFilesPlugin(options) {
	return new StaticFilesPlugin(options);
}
