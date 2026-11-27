// SPDX-License-Identifier: AGPL-3.0-or-later
// Отрисовщик решённого дерева раскладки (Ш5.4в3, Р163): `row` и `column` — flex один в один,
// фиксированный размер — `flex: 0 0 Nrem` (пиксели темы при масштабе 100 % → rem, масштаб их тянет),
// вес — `flex: N 1 0`, по содержимому — `flex: 0 0 auto`; `min-width: 0` везде, иначе flex не даёт
// сжаться (у CSS и Taffy в GPUI разные умолчания — правило в `docs/contracts/layout.md`). Регион
// рисует реестр уровня; неизвестный — заглушка с именем.

import type {ResolvedBox} from '@kitsulan/layout/src/ResolveLayout';
import styles from '@app/kitsulan/layout/LayoutView.module.css';
import {ResizeHandle} from '@app/kitsulan/layout/ResizeHandle';
import {observer} from 'mobx-react-lite';
import type {CSSProperties, ReactNode} from 'react';

/** Пиксели темы при масштабе 100 % — в rem. */
export function rem(px: number): string {
	return `${px / 16}rem`;
}

type Axis = 'row' | 'column';
type Edge = 'start' | 'end';

/**
 * С какой стороны узла по каждой оси лежит гибкое место, которое отдаёт или берёт ширину. Ближайший
 * ряд может не знать: колонка каналов в ряду с рейлом — последняя, а гибкая страница — в ряду выше.
 */
interface Edges {
	readonly row: Edge | null;
	readonly column: Edge | null;
}

const NO_EDGES: Edges = {row: null, column: null};

function boxStyle(box: ResolvedBox, axis: Axis): CSSProperties {
	const style: CSSProperties = {};
	switch (box.size.kind) {
		case 'fixed':
			style.flex = `0 0 ${rem(box.size.px)}`;
			break;
		case 'flex':
			style.flex = `${box.size.weight} 1 0`;
			break;
		case 'auto':
			style.flex = '0 0 auto';
			break;
	}
	const minKey = axis === 'row' ? 'minWidth' : 'minHeight';
	const maxKey = axis === 'row' ? 'maxWidth' : 'maxHeight';
	if (box.min !== null) style[minKey] = rem(box.min);
	if (box.max !== null) style[maxKey] = rem(box.max);
	return style;
}

interface LayoutViewProps {
	readonly box: ResolvedBox;
	/** Ось родителя: по ней — размер узла. */
	readonly axis: Axis;
	readonly render: (region: string) => ReactNode | undefined;
	/** Регион без содержимого (слот пуст) — прячется, место отдаёт соседям. */
	readonly isEmpty?: (region: string) => boolean;
	/** Сторона гибкого места по осям — от предков (`Edges`). */
	readonly edges?: Edges;
}

export const LayoutView = observer(({box, axis, render, isEmpty, edges = NO_EDGES}: LayoutViewProps) => {
	const style = boxStyle(box, axis);
	if (box.kind !== 'region') {
		const childAxis: Axis = box.kind;
		return (
			<div className={box.kind === 'row' ? styles.row : styles.column} style={style} data-kitsulan-layout={box.kind}>
				{box.children.map((child, childIndex) => {
					const flexAfter = box.children.slice(childIndex + 1).some((other) => other.size.kind === 'flex');
					const flexBefore = box.children.slice(0, childIndex).some((other) => other.size.kind === 'flex');
					const local: Edge | null = flexAfter ? 'end' : flexBefore ? 'start' : null;
					return (
						<LayoutView
							key={child.id ?? `${child.kind}-${childIndex}`}
							box={child}
							axis={childAxis}
							render={render}
							isEmpty={isEmpty}
							edges={{...edges, [childAxis]: local ?? edges[childAxis]}}
						/>
					);
				})}
			</div>
		);
	}
	const region = box.region ?? '';
	const content = render(region);
	// Ручка — со стороны гибкого места, которое отдаёт ширину; не нашлось — с конца.
	const edge = edges[axis] ?? 'end';
	if (isEmpty?.(region)) style.display = 'none';
	return (
		<div className={styles.region} style={style} data-kitsulan-region={region}>
			{content === undefined ? <div className={styles.unknown}>{region}</div> : content}
			{box.resizable && <ResizeHandle box={box} axis={axis} edge={edge} />}
		</div>
	);
});
