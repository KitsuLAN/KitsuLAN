// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, it} from 'vitest';
import type {LayoutDocument} from './LayoutTypes';
import {parseLayout} from './ParseLayout';
import {deltaFor, type ResolveContext, resolveLevel, visibleRegions} from './ResolveLayout';

function document(text: string): LayoutDocument {
	const result = parseLayout(text);
	if (!result.ok) throw new Error(JSON.stringify(result.problems));
	return result.document;
}

const LAYOUT = document(`layout version=1 {
	window {
		desktop {
			row {
				guild-rail width=72 hide-below=500
				sidebar width=320 min-width=200 max-width=480 resizable=#true
				column flex=1 {
					nagbars
					content flex=1
				}
			}
		}
		phone {
			screens {
				screen "list" { row { guild-rail width=72; sidebar flex=1 } }
				screen "chat" { content }
			}
		}
	}
}`);

const desktop: ResolveContext = {formFactor: 'desktop', viewportWidth: 1280, screen: null, deltas: new Map()};

describe('resolveLevel', () => {
	it('стол: размеры вдоль оси родителя, корень — всё окно', () => {
		const root = resolveLevel(LAYOUT.window, desktop);
		expect(root.size).toEqual({kind: 'flex', weight: 1});
		expect(root.children.map((box) => [box.region ?? box.kind, box.size])).toEqual([
			['guild-rail', {kind: 'fixed', px: 72}],
			['sidebar', {kind: 'fixed', px: 320}],
			['column', {kind: 'flex', weight: 1}],
		]);
		const column = root.children[2];
		expect(column.children.map((box) => [box.region, box.size.kind])).toEqual([
			['nagbars', 'auto'],
			['content', 'flex'],
		]);
	});

	it('сдвиг человека — в пределах темы; без сдвига — ширина темы', () => {
		const wider = resolveLevel(LAYOUT.window, {...desktop, deltas: new Map([['sidebar', 400]])});
		expect(wider.children[1].size).toEqual({kind: 'fixed', px: 480});
		const sidebar = resolveLevel(LAYOUT.window, desktop).children[1];
		expect(sidebar.base).toBe(320);
		expect(deltaFor(sidebar, 250)).toBe(-70);
		expect(deltaFor(sidebar, 100)).toBe(-120);
	});

	it('hide-below: узкое окно прячет узел', () => {
		expect(visibleRegions(resolveLevel(LAYOUT.window, {...desktop, viewportWidth: 400}))).toEqual([
			'sidebar',
			'nagbars',
			'content',
		]);
	});

	it('телефон: экран по маршруту, неизвестный — первый; без варианта телефона — стол', () => {
		const phone = {...desktop, formFactor: 'phone' as const};
		expect(visibleRegions(resolveLevel(LAYOUT.window, {...phone, screen: 'chat'}))).toEqual(['content']);
		expect(visibleRegions(resolveLevel(LAYOUT.window, {...phone, screen: 'nope'}))).toEqual([
			'guild-rail',
			'sidebar',
		]);
		const onlyDesktop = document('layout version=1 { window { desktop { content } } }');
		expect(visibleRegions(resolveLevel(onlyDesktop.window, phone))).toEqual(['content']);
	});
});
