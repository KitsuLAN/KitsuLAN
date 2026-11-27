// SPDX-License-Identifier: AGPL-3.0-or-later
// Ручка ширины региона `resizable` (Ш5.4в3): тянется мышью, пальцем и стрелками; новая ширина —
// сдвигом от темы в пределах её `min`/`max` (`LayoutStore`). Сторона и направление — от места
// региона: регион у левого края тянется вправо, у правого — влево; RTL учитывается.

import LayoutStore from '@app/kitsulan/layout/LayoutStore';
import styles from '@app/kitsulan/layout/ResizeHandle.module.css';
import {deltaFor, type ResolvedBox} from '@kitsulan/layout/src/ResolveLayout';
import {type KeyboardEvent, type PointerEvent, useRef} from 'react';

const STEP_PX = 8;

function rootPx(): number {
	return Number.parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
}

export function ResizeHandle({box, axis, edge}: {box: ResolvedBox; axis: 'row' | 'column'; edge: 'start' | 'end'}) {
	const drag = useRef<{start: number; px: number; sign: number} | null>(null);
	const current = box.size.kind === 'fixed' ? box.size.px : (box.base ?? 0);
	const id = box.id ?? '';
	const horizontal = axis === 'row';
	const rtl = document.documentElement.dir === 'rtl';
	// Тянуть «к концу» — шире, если ручка на конце региона.
	const sign = (edge === 'end' ? 1 : -1) * (horizontal && rtl ? -1 : 1);

	const apply = (px: number) => LayoutStore.setDelta(id, deltaFor(box, px));

	const onPointerDown = (event: PointerEvent<HTMLDivElement>) => {
		event.preventDefault();
		event.currentTarget.setPointerCapture(event.pointerId);
		drag.current = {start: horizontal ? event.clientX : event.clientY, px: current, sign};
	};
	const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
		const state = drag.current;
		if (state === null) return;
		// Экранные пиксели → пиксели темы при масштабе 100 %.
		const moved = ((horizontal ? event.clientX : event.clientY) - state.start) * (16 / rootPx());
		apply(state.px + moved * state.sign);
	};
	const onPointerUp = () => {
		drag.current = null;
	};
	const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
		const grow = horizontal ? ['ArrowRight', 'ArrowLeft'] : ['ArrowDown', 'ArrowUp'];
		const index = grow.indexOf(event.key);
		if (index === -1) return;
		event.preventDefault();
		apply(current + (index === 0 ? STEP_PX : -STEP_PX) * sign);
	};

	return (
		// biome-ignore lint/a11y/useSemanticElements: разделитель с клавиатурой — роль separator
		<div
			role="separator"
			aria-orientation={horizontal ? 'vertical' : 'horizontal'}
			aria-valuenow={Math.round(current)}
			aria-valuemin={box.min ?? undefined}
			aria-valuemax={box.max ?? undefined}
			tabIndex={0}
			className={[styles.handle, horizontal ? styles.vertical : styles.horizontal, styles[edge]].join(' ')}
			onPointerDown={onPointerDown}
			onPointerMove={onPointerMove}
			onPointerUp={onPointerUp}
			onPointerCancel={onPointerUp}
			onDoubleClick={() => LayoutStore.setDelta(id, 0)}
			onKeyDown={onKeyDown}
			data-kitsulan-resize={id}
		/>
	);
}
