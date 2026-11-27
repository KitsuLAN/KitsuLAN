// SPDX-License-Identifier: AGPL-3.0-or-later
// Пример «каналы справа» из описания формата (`docs/contracts/layout.md` § 5) — рабочий: описание не
// расходится с разборщиком.

import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {expect, it} from 'vitest';
import {parseLayout} from './ParseLayout';
import {resolveLevel, visibleRegions} from './ResolveLayout';

const contract = readFileSync(
	fileURLToPath(new URL('../../../../docs/contracts/layout.md', import.meta.url)),
	'utf8',
);

it('пример из описания формата разбирается без замечаний: каналы справа', () => {
	const example = contract.slice(contract.indexOf('## 5.')).match(/```kdl\n([\s\S]*?)```/)?.[1] ?? '';
	const result = parseLayout(example);
	expect(result.problems).toEqual([]);
	if (!result.ok) return;
	const ctx = {formFactor: 'desktop' as const, viewportWidth: 1280, screen: null, deltas: new Map()};
	expect(visibleRegions(resolveLevel(result.document.window, ctx))).toEqual([
		'nagbars',
		'guild-rail',
		'content',
		'sidebar',
		'user-area',
	]);
});
