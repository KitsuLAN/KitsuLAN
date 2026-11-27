// SPDX-License-Identifier: AGPL-3.0-or-later

import {describe, expect, it} from 'vitest';
import {parseLayout} from './ParseLayout';

const wrap = (desktop: string, extra = '') => `layout version=1 {
	window {
		desktop {
			${desktop}
		}
	}
	${extra}
}
`;

function codes(text: string) {
	const result = parseLayout(text);
	return result.problems.map((problem) => [problem.severity, problem.code, problem.detail]);
}

describe('parseLayout', () => {
	it('разбирает дерево: регионы, размеры, id по умолчанию — имя', () => {
		const result = parseLayout(
			wrap('row { sidebar width=320 min-width=200 resizable=#true; content flex=1 id="main" }'),
		);
		expect(result.ok).toBe(true);
		if (!result.ok) return;
		const root = result.document.window.desktop;
		expect(root.kind).toBe('row');
		if (root.kind !== 'row') return;
		expect(root.children).toMatchObject([
			{kind: 'region', region: 'sidebar', id: 'sidebar', width: 320, minWidth: 200, resizable: true},
			{kind: 'region', region: 'content', id: 'main', flex: 1, resizable: false},
		]);
		expect(result.document.shell).toBeNull();
	});

	it('синтаксис — ошибка с местом; true без # — подсказка про KDL v1', () => {
		const broken = parseLayout('layout version=1 {\n\twindow {\n');
		expect(broken.ok).toBe(false);
		expect(broken.problems[0]).toMatchObject({severity: 'error', code: 'syntax'});
		expect(broken.problems[0].at?.line).toBeGreaterThan(0);

		const v1 = parseLayout(wrap('row { sidebar width=320 resizable=true; content flex=1 }'));
		expect(v1.ok).toBe(false);
		expect(v1.problems).toContainEqual(
			expect.objectContaining({code: 'v1-keyword', detail: 'true', at: {line: 4, column: 38}}),
		);
	});

	it('неизвестный регион и свойство — предупреждения, раскладка применима', () => {
		const result = parseLayout(wrap('row { clock width=40; content flex=1 widht=3 }'));
		expect(result.ok).toBe(true);
		expect(result.problems.map((p) => [p.severity, p.code, p.detail])).toEqual([
			['warning', 'unknown-region', 'clock'],
			['warning', 'unknown-property', 'widht'],
		]);
	});

	it('нет обязательного региона, повтор id, конфликт размеров — ошибки', () => {
		expect(codes(wrap('row { sidebar width=300 }'))).toContainEqual(['error', 'missing-region', 'content']);
		expect(codes(wrap('row { content flex=1; sidebar id="content" width=10 }'))).toContainEqual([
			'error',
			'duplicate-id',
			'content',
		]);
		expect(codes(wrap('row { content width=10 flex=1 }'))).toContainEqual(['error', 'size-conflict', 'content']);
		expect(codes(wrap('row { content flex=1 resizable=#true }'))).toContainEqual([
			'error',
			'resizable-needs-width',
			'content',
		]);
		expect(codes(wrap('row { content flex=0 }'))).toContainEqual(['error', 'bad-value', 'flex']);
		expect(codes(wrap('row { content flex=1 { sidebar } }'))).toContainEqual(['error', 'children', 'content']);
	});

	it('размер поперёк оси — предупреждение, свойство пропадает', () => {
		const result = parseLayout(wrap('row { column { sidebar width=300; content flex=1 } }'));
		expect(result.problems.map((p) => [p.severity, p.code, p.detail])).toEqual([['warning', 'cross-axis', 'width']]);
		expect(result.ok).toBe(true);
	});

	it('версия и разделы', () => {
		expect(codes('layout version=2 { }')).toEqual([['error', 'version', 'layout version=1']]);
		expect(codes('layout version=1 { shell { desktop { windows } } }')).toContainEqual([
			'error',
			'missing-section',
			'window',
		]);
		expect(codes(wrap('content', 'theme-colors { }'))).toEqual([['warning', 'unknown-section', 'theme-colors']]);
	});

	it('экраны телефона: регион может повторяться на разных экранах, обязательный — хоть на одном', () => {
		const text = `layout version=1 {
	window {
		desktop { content }
		phone {
			screens {
				screen "list" { row { guild-rail width=72; sidebar flex=1 } }
				screen "chat" { content }
			}
		}
	}
}`;
		const result = parseLayout(text);
		expect(result.ok).toBe(true);
		expect(codes(text.replace('screen "chat"', 'screen'))).toContainEqual(['error', 'screen-name', 'screen']);
	});

	it('оболочка: свои регионы и свой обязательный', () => {
		expect(codes(wrap('content', 'shell { desktop { row { instances width=56; windows flex=1 } } }'))).toEqual([]);
		expect(codes(wrap('content', 'shell { desktop { instances } }'))).toContainEqual([
			'error',
			'missing-region',
			'windows',
		]);
		expect(codes(wrap('content', 'shell { desktop { row { windows; sidebar } } }'))).toContainEqual([
			'warning',
			'unknown-region',
			'sidebar',
		]);
	});
});
