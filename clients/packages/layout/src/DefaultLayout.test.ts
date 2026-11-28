// SPDX-License-Identifier: AGPL-3.0-or-later

import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {describe, expect, it} from 'vitest';
import defaultLayout from './default-layout.json';
import {parseLayout} from './ParseLayout';
import {resolveLevel, visibleRegions} from './ResolveLayout';

const kdl = readFileSync(fileURLToPath(new URL('./default-layout.kdl', import.meta.url)), 'utf8');

describe('раскладка по умолчанию', () => {
	it('разбирается без замечаний, и JSON не отстал от KDL (pnpm generate)', () => {
		const result = parseLayout(kdl);
		expect(result.problems).toEqual([]);
		expect(result.ok && JSON.parse(JSON.stringify(result.document))).toEqual(defaultLayout);
	});

	it('стол и телефон: окно и оболочка', () => {
		const result = parseLayout(kdl);
		if (!result.ok) throw new Error('раскладка по умолчанию не разобралась');
		const {window, shell} = result.document;
		const ctx = {formFactor: 'desktop' as const, viewportWidth: 1280, screen: null, deltas: new Map()};
		expect(visibleRegions(resolveLevel(window, ctx))).toEqual([
			'guild-rail',
			'sidebar',
			'user-area',
			'nagbars',
			'content',
		]);
		expect(visibleRegions(resolveLevel(window, {...ctx, formFactor: 'phone', screen: 'chat'}))).toEqual([
			'nagbars',
			'content',
		]);
		expect(shell && visibleRegions(resolveLevel(shell, {...ctx, screen: 'column'}))).toEqual([
			'instances',
			'tabs',
			'windows',
		]);
		expect(shell && visibleRegions(resolveLevel(shell, {...ctx, screen: 'list'}))).toEqual(['tabs', 'windows']);
		expect(shell && visibleRegions(resolveLevel(shell, {...ctx, formFactor: 'phone'}))).toEqual(['windows']);
	});
});
