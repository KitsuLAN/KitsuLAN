// SPDX-License-Identifier: AGPL-3.0-or-later
// Разбор и проверка файла раскладки (Ш5.4в3, Р163, `docs/contracts/layout.md`): KDL v2 строго, без v1.
// Ошибки — со строкой и столбцом; неизвестный регион и неизвестное свойство — предупреждения:
// регион станет заглушкой, свойство пропадёт. Ошибка — раскладку не применяют, остаётся прежняя.

import {type Document, type Entry, getLocation, InvalidKdlError, type Node, parse} from '@bgotink/kdl';
import {LEVEL_REGIONS, REQUIRED_REGIONS} from './LayoutRegions';
import type {
	LayoutDocument,
	LayoutLevel,
	LayoutNode,
	LayoutPosition,
	LayoutProblem,
	LayoutProblemCode,
	LayoutSizes,
	LevelLayout,
	RegionNode,
} from './LayoutTypes';

export type ParseResult =
	| {readonly ok: true; readonly document: LayoutDocument; readonly problems: ReadonlyArray<LayoutProblem>}
	| {readonly ok: false; readonly problems: ReadonlyArray<LayoutProblem>};

const SIZE_PROPS = {
	width: 'width',
	height: 'height',
	flex: 'flex',
	'min-width': 'minWidth',
	'max-width': 'maxWidth',
	'min-height': 'minHeight',
	'max-height': 'maxHeight',
	'hide-below': 'hideBelow',
} as const satisfies Record<string, keyof LayoutSizes>;

const CONTAINERS = new Set(['row', 'column']);

type Axis = 'row' | 'column';

/** Свойства поперёк оси: решатель их не берёт — поперёк ребёнок тянется на всё место. */
const CROSS: Readonly<Record<Axis, ReadonlyArray<keyof LayoutSizes>>> = {
	row: ['height', 'minHeight', 'maxHeight'],
	column: ['width', 'minWidth', 'maxWidth'],
};

class Problems {
	readonly list: Array<LayoutProblem> = [];

	add(severity: LayoutProblem['severity'], code: LayoutProblemCode, detail: string, at: LayoutPosition | null): void {
		this.list.push({severity, code, detail, at});
	}

	get failed(): boolean {
		return this.list.some((problem) => problem.severity === 'error');
	}
}

function position(element: Node | Entry | Document): LayoutPosition | null {
	const start = getLocation(element)?.start;
	return start === undefined ? null : {line: start.line, column: start.column};
}

/**
 * Синтаксис KDL: место ошибки и подсказка про `true`, `false`, `null` без `#` из KDL v1. Разборщик
 * ставит место ошибки сразу за словом — слово ищется по обе стороны, место — на его начало.
 */
function syntaxProblems(text: string, error: InvalidKdlError, problems: Problems): void {
	const errors = error.errors?.length ? error.errors : [error];
	for (const item of errors) {
		const start = item.start;
		if (start === undefined) {
			problems.add('error', 'syntax', item.message, null);
			continue;
		}
		const at = {line: start.line, column: start.column};
		const before = /(?:^|[^\w#])(true|false|null)$/.exec(text.slice(0, start.offset));
		const after = /^(true|false|null)\b/.exec(text.slice(start.offset));
		if (before !== null) {
			problems.add('error', 'v1-keyword', before[1], {line: at.line, column: at.column - before[1].length});
		} else if (after !== null) {
			problems.add('error', 'v1-keyword', after[1], at);
		} else {
			problems.add('error', 'syntax', item.message, at);
		}
	}
}

function numberProperty(entry: Entry, name: string, problems: Problems): number | null {
	const value = entry.getValue();
	if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
		problems.add('error', 'bad-value', name, position(entry));
		return null;
	}
	if (name === 'flex' && value === 0) {
		problems.add('error', 'bad-value', name, position(entry));
		return null;
	}
	return value;
}

function noArguments(node: Node, problems: Problems): void {
	if (node.getArguments().length > 0) problems.add('error', 'bad-value', node.getName(), position(node));
}

/** Размеры узла вдоль оси родителя; `extra` — свойства, которые разбирает вызывающий. */
function sizes(node: Node, axis: Axis, problems: Problems, extra: ReadonlySet<string>): LayoutSizes {
	const result: {-readonly [K in keyof LayoutSizes]: number | null} = {
		width: null,
		height: null,
		flex: null,
		minWidth: null,
		maxWidth: null,
		minHeight: null,
		maxHeight: null,
		hideBelow: null,
	};
	for (const entry of node.getPropertyEntries()) {
		const name = entry.getName() ?? '';
		if (name in SIZE_PROPS) {
			result[SIZE_PROPS[name as keyof typeof SIZE_PROPS]] = numberProperty(entry, name, problems);
		} else if (!extra.has(name)) {
			problems.add('warning', 'unknown-property', name, position(entry));
		}
	}
	for (const key of CROSS[axis]) {
		if (result[key] !== null) {
			const name = Object.entries(SIZE_PROPS).find(([, field]) => field === key)?.[0] ?? key;
			problems.add('warning', 'cross-axis', name, position(node.getPropertyEntry(name) ?? node));
			result[key] = null;
		}
	}
	const along = axis === 'row' ? result.width : result.height;
	if (result.flex !== null && along !== null) {
		problems.add('error', 'size-conflict', node.getName(), position(node));
	}
	return result;
}

function children(node: Node): ReadonlyArray<Node> {
	return node.children?.nodes ?? [];
}

function tree(node: Node, axis: Axis, level: LayoutLevel, problems: Problems): LayoutNode {
	const name = node.getName();
	const at = position(node);
	noArguments(node, problems);

	if (CONTAINERS.has(name)) {
		const kids = children(node);
		if (kids.length === 0) problems.add('error', 'children', name, at);
		return {
			kind: name as Axis,
			...sizes(node, axis, problems, new Set()),
			children: kids.map((child) => tree(child, name as Axis, level, problems)),
			at,
		};
	}

	if (name === 'screens') {
		for (const entry of node.getPropertyEntries()) {
			problems.add('warning', 'unknown-property', entry.getName() ?? '', position(entry));
		}
		const screens = children(node).flatMap((child) => {
			const screen = child.getArgument(0);
			if (child.getName() !== 'screen' || typeof screen !== 'string' || screen === '') {
				problems.add('error', 'screen-name', child.getName(), position(child));
				return [];
			}
			const only = single(child, axis, level, problems);
			return only === null ? [] : [{name: screen, node: only}];
		});
		if (screens.length === 0) problems.add('error', 'children', name, at);
		return {kind: 'screens', screens, at};
	}

	if (children(node).length > 0) problems.add('error', 'children', name, at);
	if (!LEVEL_REGIONS[level].includes(name)) problems.add('warning', 'unknown-region', name, at);
	const id = node.getProperty('id');
	const resizable = node.getProperty('resizable');
	if (id !== undefined && (typeof id !== 'string' || id === '')) {
		problems.add('error', 'bad-value', 'id', position(node.getPropertyEntry('id') ?? node));
	}
	if (resizable !== undefined && typeof resizable !== 'boolean') {
		problems.add('error', 'bad-value', 'resizable', position(node.getPropertyEntry('resizable') ?? node));
	}
	const region: RegionNode = {
		kind: 'region',
		region: name,
		id: typeof id === 'string' && id !== '' ? id : name,
		resizable: resizable === true,
		...sizes(node, axis, problems, new Set(['id', 'resizable'])),
		at,
	};
	if (region.resizable && (axis === 'row' ? region.width : region.height) === null) {
		problems.add('error', 'resizable-needs-width', name, at);
	}
	return region;
}

/** Ровно один узел внутри `desktop`, `phone` или `screen`; корень варианта — как в `column`. */
function single(node: Node, axis: Axis, level: LayoutLevel, problems: Problems): LayoutNode | null {
	const kids = children(node);
	if (kids.length !== 1) {
		problems.add('error', 'variant', node.getName(), position(node));
		return null;
	}
	return tree(kids[0], axis, level, problems);
}

function regions(node: LayoutNode, into: Array<RegionNode>): Array<RegionNode> {
	switch (node.kind) {
		case 'region':
			into.push(node);
			break;
		case 'screens':
			for (const screen of node.screens) regions(screen.node, into);
			break;
		default:
			for (const child of node.children) regions(child, into);
	}
	return into;
}

/** Обязательные регионы на месте, id не повторяются — в каждом варианте отдельно. */
function checkVariant(root: LayoutNode, level: LayoutLevel, at: LayoutPosition | null, problems: Problems): void {
	const found = regions(root, []);
	for (const required of REQUIRED_REGIONS[level]) {
		if (!found.some((region) => region.region === required)) problems.add('error', 'missing-region', required, at);
	}
	// На телефоне экраны взаимоисключающие: один регион на разных экранах — не повтор.
	const lists =
		root.kind === 'screens' ? root.screens.map((screen) => regions(screen.node, [])) : [found];
	for (const list of lists) {
		const seen = new Set<string>();
		for (const region of list) {
			if (seen.has(region.id)) problems.add('error', 'duplicate-id', region.id, region.at);
			seen.add(region.id);
		}
	}
}

function levelLayout(node: Node, level: LayoutLevel, problems: Problems): LevelLayout | null {
	noArguments(node, problems);
	let desktop: LayoutNode | null = null;
	let phone: LayoutNode | null = null;
	for (const child of children(node)) {
		const name = child.getName();
		if (name !== 'desktop' && name !== 'phone') {
			problems.add('warning', 'unknown-section', name, position(child));
			continue;
		}
		if ((name === 'desktop' ? desktop : phone) !== null) {
			problems.add('error', 'variant', name, position(child));
			continue;
		}
		const root = single(child, 'column', level, problems);
		if (root !== null) checkVariant(root, level, position(child), problems);
		if (name === 'desktop') desktop = root;
		else phone = root;
	}
	if (desktop === null) {
		problems.add('error', 'missing-section', `${level} desktop`, position(node));
		return null;
	}
	return {desktop, phone};
}

/** Разобрать и проверить файл раскладки. */
export function parseLayout(text: string): ParseResult {
	const problems = new Problems();
	let document: Document;
	try {
		document = parse(text, {as: 'document', storeLocations: true});
	} catch (error) {
		if (!(error instanceof InvalidKdlError)) throw error;
		syntaxProblems(text, error, problems);
		return {ok: false, problems: problems.list};
	}

	const roots = document.nodes;
	const layout = roots.find((node) => node.getName() === 'layout');
	if (layout === undefined || roots.length !== 1 || layout.getProperty('version') !== 1) {
		problems.add('error', 'version', 'layout version=1', layout === undefined ? null : position(layout));
		return {ok: false, problems: problems.list};
	}

	let window: LevelLayout | null = null;
	let shell: LevelLayout | null = null;
	let sawWindow = false;
	for (const section of children(layout)) {
		const name = section.getName();
		if (name === 'window' || name === 'shell') {
			if ((name === 'window' && sawWindow) || (name === 'shell' && shell !== null)) {
				problems.add('error', 'variant', name, position(section));
				continue;
			}
			const parsed = levelLayout(section, name, problems);
			if (name === 'window') {
				sawWindow = true;
				window = parsed;
			} else {
				shell = parsed;
			}
		} else {
			problems.add('warning', 'unknown-section', name, position(section));
		}
	}
	if (!sawWindow) problems.add('error', 'missing-section', 'window', position(layout));

	if (problems.failed || window === null) return {ok: false, problems: problems.list};
	return {ok: true, document: {version: 1, window, shell}, problems: problems.list};
}
