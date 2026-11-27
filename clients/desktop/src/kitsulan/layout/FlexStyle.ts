// SPDX-License-Identifier: AGPL-3.0-or-later
// Узел решённого дерева на flex (Ш5.4в3, Р163, Р166): фиксированный размер — `flex: 0 0 Nrem`
// (пиксели темы при масштабе 100 % → rem, масштаб их тянет), вес — `flex: N 1 0`, по содержимому —
// `flex: 0 0 auto`; пределы — вдоль оси родителя. Одна формула для окна, скелета React и скрипта
// заставки — поэтому без React. Ширина окна для `hide-below` — тоже в пикселях темы.

import type {ResolvedBox} from '@kitsulan/layout/src/ResolveLayout';

export type Axis = 'row' | 'column';

/** Свойства CSS в записи React (`minWidth`); строку для `style` даёт `cssText`. */
export interface FlexStyle {
	flex: string;
	minWidth?: string;
	maxWidth?: string;
	minHeight?: string;
	maxHeight?: string;
}

/** Пиксели темы при масштабе 100 % — в rem. */
export function rem(px: number): string {
	return `${px / 16}rem`;
}

/** Ширина окна в пикселях темы при масштабе 100 % — для `hide-below`. */
export function viewportThemeWidth(): number {
	const fontSize = Number.parseFloat(getComputedStyle(document.documentElement).fontSize);
	return window.innerWidth * (16 / (fontSize > 0 ? fontSize : 16));
}

export function flexStyle(box: ResolvedBox, axis: Axis): FlexStyle {
	const style: FlexStyle = {flex: '0 0 auto'};
	switch (box.size.kind) {
		case 'fixed':
			style.flex = `0 0 ${rem(box.size.px)}`;
			break;
		case 'flex':
			style.flex = `${box.size.weight} 1 0`;
			break;
		case 'auto':
			break;
	}
	if (box.min !== null) style[axis === 'row' ? 'minWidth' : 'minHeight'] = rem(box.min);
	if (box.max !== null) style[axis === 'row' ? 'maxWidth' : 'maxHeight'] = rem(box.max);
	return style;
}

/** Запись свойств — в строку атрибута `style`: `minWidth` → `min-width`, `--x` — как есть. */
export function cssText(style: Readonly<Record<string, string | undefined>>): string {
	return Object.entries(style)
		.filter((entry): entry is [string, string] => entry[1] !== undefined)
		.map(([key, value]) => `${key.startsWith('--') ? key : key.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}:${value}`)
		.join(';');
}
