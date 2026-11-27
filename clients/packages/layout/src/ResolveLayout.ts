// SPDX-License-Identifier: AGPL-3.0-or-later
// Решатель раскладки (Ш5.4в3, Р163): вариант уровня (стол или телефон), экран по маршруту, узлы,
// скрытые по ширине окна, размеры вдоль оси родителя и сдвиги ширины, которые задал человек (по
// образцу larperCord: тема свою ширину не теряет, сдвиг переживает смену темы). Результат —
// дерево из `row`, `column` и регионов, которое отрисовщик кладёт на flex один в один.

import type {FormFactor, LayoutNode, LevelLayout} from './LayoutTypes';

export type ResolvedSize =
	| {readonly kind: 'fixed'; readonly px: number}
	| {readonly kind: 'flex'; readonly weight: number}
	/** Ни размера, ни веса — по содержимому. */
	| {readonly kind: 'auto'};

export interface ResolvedBox {
	readonly kind: 'row' | 'column' | 'region';
	readonly region: string | null;
	readonly id: string | null;
	/** Вдоль оси родителя: в `row` — ширина, в `column` — высота. */
	readonly size: ResolvedSize;
	readonly min: number | null;
	readonly max: number | null;
	readonly resizable: boolean;
	/** Размер из темы до сдвига человека — для ручки и сброса. */
	readonly base: number | null;
	readonly children: ReadonlyArray<ResolvedBox>;
}

export interface ResolveContext {
	readonly formFactor: FormFactor;
	/** Ширина окна в пикселях при масштабе 100 %: для `hide-below`. */
	readonly viewportWidth: number;
	/** Экран телефона по маршруту (`list`, `chat`…); `null` или неизвестный — первый. */
	readonly screen: string | null;
	/** Сдвиги ширины по id региона. */
	readonly deltas: ReadonlyMap<string, number>;
}

type Axis = 'row' | 'column';

function clamp(value: number, min: number | null, max: number | null): number {
	return Math.min(max ?? Number.POSITIVE_INFINITY, Math.max(min ?? 0, value));
}

function hidden(node: LayoutNode, ctx: ResolveContext): boolean {
	return node.kind !== 'screens' && node.hideBelow !== null && ctx.viewportWidth < node.hideBelow;
}

function resolveNode(node: LayoutNode, axis: Axis, ctx: ResolveContext): ResolvedBox {
	if (node.kind === 'screens') {
		const chosen = node.screens.find((screen) => screen.name === ctx.screen) ?? node.screens[0];
		return resolveNode(chosen.node, axis, ctx);
	}
	const along = axis === 'row' ? node.width : node.height;
	const min = axis === 'row' ? node.minWidth : node.minHeight;
	const max = axis === 'row' ? node.maxWidth : node.maxHeight;
	const resizable = node.kind === 'region' && node.resizable && along !== null;
	const id = node.kind === 'region' ? node.id : null;

	let size: ResolvedSize;
	if (along !== null) {
		const delta = resizable && id !== null ? (ctx.deltas.get(id) ?? 0) : 0;
		size = {kind: 'fixed', px: clamp(along + delta, min, max)};
	} else if (node.flex !== null) {
		size = {kind: 'flex', weight: node.flex};
	} else {
		size = {kind: 'auto'};
	}

	return {
		kind: node.kind === 'region' ? 'region' : node.kind,
		region: node.kind === 'region' ? node.region : null,
		id,
		size,
		min,
		max,
		resizable,
		base: resizable ? along : null,
		children:
			node.kind === 'region'
				? []
				: node.children
						.filter((child) => !hidden(child, ctx))
						.map((child) => resolveNode(child, node.kind, ctx)),
	};
}

/** Решить уровень: корень занимает всё окно уровня. */
export function resolveLevel(level: LevelLayout, ctx: ResolveContext): ResolvedBox {
	const root = ctx.formFactor === 'phone' && level.phone !== null ? level.phone : level.desktop;
	const box = resolveNode(root, 'column', ctx);
	return {...box, size: {kind: 'flex', weight: 1}};
}

/** Видимые регионы решённого дерева — по порядку. */
export function visibleRegions(box: ResolvedBox): Array<string> {
	return box.kind === 'region' && box.region !== null ? [box.region] : box.children.flatMap(visibleRegions);
}

/** Сдвиг, который даст региону ширину `px` в пределах темы. */
export function deltaFor(box: ResolvedBox, px: number): number {
	if (!box.resizable || box.base === null) return 0;
	return clamp(px, box.min, box.max) - box.base;
}
