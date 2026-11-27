// SPDX-License-Identifier: AGPL-3.0-or-later
// Скелет окна, пока приложение подключается (Ш5.4в3, Р166): то же пустое окно, что у заставки при
// запуске (`WindowSkeleton`), — по раскладке из `LayoutStore`. Заставка сменяется скелетом без скачка.

import MobileLayout from '@app/features/ui/state/MobileLayout';
import LayoutStore from '@app/kitsulan/layout/LayoutStore';
import {useViewportThemeWidth} from '@app/kitsulan/layout/WindowLayout';
import {
	SKELETON_CLASS,
	SKELETON_REGION_ATTRIBUTE,
	type SkeletonNode,
	windowSkeleton,
} from '@app/kitsulan/layout/WindowSkeleton';
import {observer} from 'mobx-react-lite';
import type {CSSProperties} from 'react';

function SkeletonBox({node}: {readonly node: SkeletonNode}) {
	const region = node.region === null ? {} : {[SKELETON_REGION_ATTRIBUTE]: node.region};
	return (
		<div className={SKELETON_CLASS.box} style={node.style as CSSProperties} {...region}>
			{node.children.map((child, index) => (
				// У узлов нет своих id, а дерево меняется только целиком: порядок — ключ.
				<SkeletonBox key={index} node={child} />
			))}
		</div>
	);
}

export const WindowSkeletonView = observer(({pathname}: {readonly pathname: string}) => {
	const viewportWidth = useViewportThemeWidth();
	const skeleton = windowSkeleton({
		pathname,
		phone: MobileLayout.enabled,
		viewportWidth,
		level: LayoutStore.document.window,
		deltas: LayoutStore.deltas,
	});
	return (
		<div className={SKELETON_CLASS.window}>
			{skeleton.root !== null && <SkeletonBox node={skeleton.root} />}
			{skeleton.bottomNav && <div className={SKELETON_CLASS.bottomNav} />}
		</div>
	);
});
