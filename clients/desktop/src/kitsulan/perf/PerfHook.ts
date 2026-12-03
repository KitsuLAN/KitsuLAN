// SPDX-License-Identifier: AGPL-3.0-or-later
// Замеры клиента (Р333): разбивка коммитов React по компонентам — свой `__REACT_DEVTOOLS_GLOBAL_HOOK__`,
// как у React DevTools. Только в профилирующей сборке (`KITSULAN_PROFILE=1`: `react-dom/profiling`, имена
// функций сохранены): React пишет в каждое волокно `actualDuration`, крючок обходит дерево после коммита и
// складывает собственное время отрисованных компонентов. Ставится до загрузки React (`installPerfHook`);
// React DevTools в браузере уже есть — не трогаем.

interface Fiber {
	readonly tag: number;
	readonly type: unknown;
	readonly flags: number;
	readonly actualDuration?: number;
	readonly child: Fiber | null;
	readonly sibling: Fiber | null;
	readonly alternate: Fiber | null;
}

interface FiberRoot {
	readonly current: Fiber;
}

/** Волокно отрисовалось в этом коммите (`PerformedWork` в React). */
const PERFORMED_WORK = 1;

/** Виды волокон-компонентов (`WorkTag` React): функция, класс, forwardRef, memo, простой memo. */
const COMPONENT_TAGS = new Set([0, 1, 11, 14, 15]);

function componentName(fiber: Fiber): string | null {
	if (!COMPONENT_TAGS.has(fiber.tag)) return null;
	const type = fiber.type as
		| ((...args: Array<unknown>) => unknown) & {displayName?: string}
		| {displayName?: string; name?: string; render?: {name?: string}; type?: {name?: string}}
		| null;
	if (typeof type === 'function') return type.displayName || type.name || 'Anonymous';
	return type?.displayName || type?.render?.name || type?.type?.name || type?.name || 'Anonymous';
}

interface Entry {
	renders: number;
	selfMs: number;
}

let recording: Map<string, Entry> | null = null;

/**
 * Обход дерева коммита, как у React DevTools: в ветку, чьи дети не перерисовывались (те же волокна, что в
 * прошлом коммите), не спускаемся — у её волокон флаги прошлых коммитов. Собственное время компонента —
 * его `actualDuration` без детей. Безымянный компонент (`observer(() => …)`) подписан ближайшим
 * именованным предком.
 */
function walk(root: Fiber, totals: Map<string, Entry>): void {
	const stack: Array<[Fiber, string]> = [[root, 'Root']];
	while (stack.length > 0) {
		const [node, owner] = stack.pop() as [Fiber, string];
		const name = componentName(node);
		const label = name === 'Anonymous' ? `Anonymous в ${owner}` : name;
		if (label !== null && (node.flags & PERFORMED_WORK) !== 0) {
			let children = 0;
			for (let child = node.child; child !== null; child = child.sibling) children += child.actualDuration ?? 0;
			const entry = totals.get(label) ?? {renders: 0, selfMs: 0};
			entry.renders += 1;
			entry.selfMs += Math.max(0, (node.actualDuration ?? 0) - children);
			totals.set(label, entry);
		}
		const nextOwner = name !== null && name !== 'Anonymous' ? name : owner;
		const reused = node.alternate !== null && node.child === node.alternate.child;
		if (!reused) {
			for (let child = node.child; child !== null; child = child.sibling) stack.push([child, nextOwner]);
		}
	}
}

export interface ComponentCost {
	readonly name: string;
	readonly renders: number;
	readonly selfMs: number;
}

/** Начать разбивку: с этого момента коммиты складываются по компонентам. */
export function startBreakdown(): void {
	recording = new Map();
}

/** Закончить разбивку: `top` самых дорогих компонентов по собственному времени. */
export function stopBreakdown(top = 25): Array<ComponentCost> {
	const totals = recording ?? new Map<string, Entry>();
	recording = null;
	return [...totals.entries()]
		.map(([name, entry]) => ({name, renders: entry.renders, selfMs: Math.round(entry.selfMs * 10) / 10}))
		.sort((a, b) => b.selfMs - a.selfMs)
		.slice(0, top);
}

declare global {
	interface Window {
		__REACT_DEVTOOLS_GLOBAL_HOOK__?: unknown;
	}
}

/**
 * Поставить крючок — до загрузки React (`index.tsx`, первой строкой). Явным вызовом, а не побочным
 * эффектом импорта: `sideEffects` пакета выбросил бы импорт без привязок.
 */
export function installPerfHook(): void {
	if (!import.meta.env.KITSULAN_PROFILE || typeof window === 'undefined' || window.__REACT_DEVTOOLS_GLOBAL_HOOK__) return;
	let nextId = 0;
	window.__REACT_DEVTOOLS_GLOBAL_HOOK__ = {
		isDisabled: false,
		supportsFiber: true,
		renderers: new Map(),
		inject: () => ++nextId,
		checkDCE: () => {},
		onScheduleFiberRoot: () => {},
		onCommitFiberUnmount: () => {},
		onPostCommitFiberRoot: () => {},
		onCommitFiberRoot: (_id: number, root: FiberRoot) => {
			if (recording !== null) walk(root.current, recording);
		},
	};
}
