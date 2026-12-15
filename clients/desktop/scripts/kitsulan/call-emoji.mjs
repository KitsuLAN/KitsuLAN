// SPDX-License-Identifier: AGPL-3.0-or-later
import {readFileSync} from 'node:fs';
import {join} from 'node:path';

// Один набор для всех звонков. Запросы отдельных SVG раскрыли бы код сверки в логах.
export function callEmojiAssets(root) {
	const table = readFileSync(join(root, 'clients/e2e/src/emoji.rs'), 'utf8');
	const list = table.match(/const EMOJIS: \[&str; (\d+)\] = \[([\s\S]*?)\];/);
	if (!list) throw new Error('Missing call verification emoji table');
	const dir = join(root, 'services/core/priv/static/emoji');
	const entries = Array.from(list[2].matchAll(/"([^"]+)"/g), ([, literal]) => {
		const points = Array.from(literal.matchAll(/\\u\{([0-9a-f]+)\}/g), ([, point]) => point);
		const unicode = String.fromCodePoint(...points.map((point) => Number.parseInt(point, 16)));
		const svg = readFileSync(join(dir, points.join('-') + '.svg'));
		return [unicode, 'data:image/svg+xml;base64,' + svg.toString('base64')];
	});
	if (entries.length !== Number(list[1])) throw new Error('Incomplete call verification emoji table');
	return Object.fromEntries(entries);
}
