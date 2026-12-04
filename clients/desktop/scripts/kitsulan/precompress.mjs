// SPDX-License-Identifier: AGPL-3.0-or-later

// KitsuLAN: сжатые копии сборки веб-клиента для края. Рядом с файлами сборки ложатся `.br` (brotli 11) и
// `.gz` (gzip 9), Angie отдаёт их сам (`brotli_static`, `gzip_static` — deploy/edge/routes.conf.in) и не
// сжимает на лету. Сжимаются файлы на диске после записи сборки — уже со всеми правками index.html.
// Копии одного и того же содержимого берутся из кеша: wasm-грамматики подсветки (~240 МБ, минута brotli)
// сжимаются один раз, а не в каждой сборке.

import {createHash} from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import {promisify} from 'node:util';
import zlib from 'node:zlib';

const brotliCompress = promisify(zlib.brotliCompress);
const gzip = promisify(zlib.gzip);

// Текст и wasm. Картинки, шрифты woff2 и звук уже сжаты; карты исходников браузеру не нужны и в край не идут.
const COMPRESSIBLE = /\.(?:js|mjs|css|html|json|svg|txt|xml|wasm|onnx)$/u;
// В меньших файлах выигрыш съедят заголовки.
const MIN_SIZE = 1024;
// `sw.js` после rspack переписывает scripts/build-sw.mjs (`pnpm build`) — копия осталась бы от старого.
const SKIP = new Set(['sw.js']);
// Файлов в работе одновременно: сжатие идёт в пуле потоков libuv, а больше — только больше памяти.
const PARALLEL = 8;

const ENCODINGS = [
	{
		ext: '.br',
		compress: (data) =>
			brotliCompress(data, {
				params: {
					[zlib.constants.BROTLI_PARAM_QUALITY]: zlib.constants.BROTLI_MAX_QUALITY,
					[zlib.constants.BROTLI_PARAM_SIZE_HINT]: data.length,
				},
			}),
	},
	{ext: '.gz', compress: (data) => gzip(data, {level: zlib.constants.Z_BEST_COMPRESSION})},
];

async function readCached(file) {
	try {
		return await fs.readFile(file);
	} catch (error) {
		if (error.code === 'ENOENT') return null;
		throw error;
	}
}

async function writeAtomically(file, data) {
	const temporary = `${file}.${process.pid}.tmp`;
	await fs.writeFile(temporary, data);
	await fs.rename(temporary, file);
}

async function forEachLimited(items, limit, task) {
	let next = 0;
	const worker = async () => {
		while (next < items.length) {
			await task(items[next++]);
		}
	};
	await Promise.all(Array.from({length: Math.min(limit, items.length)}, worker));
}

/** @param {{cacheDir: string}} options */
export function precompressPlugin({cacheDir}) {
	return {
		apply(compiler) {
			compiler.hooks.afterEmit.tapPromise('KitsulanPrecompressPlugin', async (compilation) => {
				const started = Date.now();
				// Крупные — первыми: самая большая грамматика (~30 МБ) сжимается полминуты и не должна остаться
				// хвостом в конце.
				const names = compilation
					.getAssets()
					.filter((asset) => COMPRESSIBLE.test(asset.name) && !SKIP.has(asset.name))
					.sort((a, b) => b.source.size() - a.source.size())
					.map((asset) => asset.name);
				await fs.mkdir(cacheDir, {recursive: true});

				const kept = new Set();
				let files = 0;
				let compressed = 0;
				await forEachLimited(names, PARALLEL, async (name) => {
					const file = path.join(compiler.outputPath, name);
					const data = await fs.readFile(file);
					if (data.length < MIN_SIZE) return;
					files++;
					const key = createHash('sha256').update(data).digest('hex');
					for (const {ext, compress} of ENCODINGS) {
						const cached = path.join(cacheDir, key + ext);
						kept.add(key + ext);
						let copy = await readCached(cached);
						if (copy === null) {
							copy = await compress(data);
							await writeAtomically(cached, copy);
							compressed++;
						}
						await fs.writeFile(file + ext, copy);
					}
				});

				// Кеш — только под последнюю сборку: старые копии не копятся.
				for (const entry of await fs.readdir(cacheDir)) {
					if (!kept.has(entry)) await fs.rm(path.join(cacheDir, entry), {force: true});
				}

				compiler
					.getInfrastructureLogger('KitsulanPrecompressPlugin')
					.info(
						`сжатые копии: ${files} файлов, заново сжато ${compressed} из ${files * ENCODINGS.length}, ` +
							`${((Date.now() - started) / 1000).toFixed(1)} с`,
					);
			});
		},
	};
}
