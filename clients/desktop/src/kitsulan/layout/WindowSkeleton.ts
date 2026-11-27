// SPDX-License-Identifier: AGPL-3.0-or-later
// Пустое окно по раскладке (Ш5.4в3, Р166): заставка при запуске и скелет React, пока приложение
// подключается, рисуют регионы окна пустыми — фон, рамка страницы, плашка панели пользователя — по
// тому же дереву и тем же правилам маршрутов, что и окно. Так заставка повторяет и раскладку темы,
// а ручные копии раскладки Fluxer не нужны. Строк каналов и сообщений в заставке нет.
// Модуль без React: дерево узлов рисуют `WindowSkeletonView` и скрипт заставки (`skeletonHtml`).

import {cssText, flexStyle, type Axis} from '@app/kitsulan/layout/FlexStyle';
import {bottomNavShown, isWindowRoute, windowHasSidebar, windowScreen} from '@app/kitsulan/layout/WindowRoutes';
import {WINDOW_REGIONS, type WindowRegion} from '@kitsulan/layout/src/LayoutRegions';
import type {LevelLayout} from '@kitsulan/layout/src/LayoutTypes';
import {type ResolvedBox, resolveLevel} from '@kitsulan/layout/src/ResolveLayout';

/** Глобальные классы: заставка рисуется до скрипта приложения, классы модулей CSS ей недоступны. */
export const SKELETON_CLASS = {
	window: 'kitsulan-skeleton-window',
	box: 'kitsulan-skeleton-box',
	bottomNav: 'kitsulan-skeleton-bottom-nav',
} as const;

/** Вид пустого региона — по имени: `WindowSkeleton.css`. */
export const SKELETON_REGION_ATTRIBUTE = 'data-kitsulan-skeleton-region';

export interface SkeletonNode {
	/** Известный регион окна; ряд, столбец и неизвестный регион темы — `null`, просто место. */
	readonly region: WindowRegion | null;
	readonly style: Readonly<Record<string, string>>;
	readonly children: ReadonlyArray<SkeletonNode>;
}

export interface WindowSkeleton {
	/** Дерево окна; маршрут не окна (профиль, уведомления телефона) — `null`, только фон. */
	readonly root: SkeletonNode | null;
	/** Нижняя навигация телефона: полоса внизу. */
	readonly bottomNav: boolean;
}

export interface WindowSkeletonInput {
	readonly pathname: string;
	readonly phone: boolean;
	/** Ширина окна в пикселях темы при масштабе 100 %. */
	readonly viewportWidth: number;
	/** Раскладка окна: темы или по умолчанию. */
	readonly level: LevelLayout;
	readonly deltas: ReadonlyMap<string, number>;
}

function knownRegion(name: string | null): WindowRegion | null {
	return WINDOW_REGIONS.find((region) => region === name) ?? null;
}

function skeletonNode(box: ResolvedBox, axis: Axis, hidden: (region: WindowRegion) => boolean): SkeletonNode {
	const style: Record<string, string> = {...flexStyle(box, axis)};
	if (box.kind !== 'region') {
		const childAxis: Axis = box.kind;
		style.flexDirection = childAxis;
		return {region: null, style, children: box.children.map((child) => skeletonNode(child, childAxis, hidden))};
	}
	const region = knownRegion(box.region);
	if (region !== null && hidden(region)) style.display = 'none';
	return {region, style, children: []};
}

export function windowSkeleton(input: WindowSkeletonInput): WindowSkeleton {
	const bottomNav = input.phone && bottomNavShown(input.pathname);
	if (!isWindowRoute(input.pathname)) return {root: null, bottomNav};
	const tree = resolveLevel(input.level, {
		formFactor: input.phone ? 'phone' : 'desktop',
		viewportWidth: input.viewportWidth,
		screen: windowScreen(input.pathname),
		deltas: input.deltas,
	});
	const sidebar = windowHasSidebar(input.pathname);
	// Как в окне: на главной колонки нет, на телефоне панели пользователя нет.
	const hidden = (region: WindowRegion) => (region === 'sidebar' && !sidebar) || (region === 'user-area' && input.phone);
	return {root: skeletonNode(tree, 'column', hidden), bottomNav};
}

function nodeHtml(node: SkeletonNode): string {
	const region = node.region === null ? '' : ` ${SKELETON_REGION_ATTRIBUTE}="${node.region}"`;
	return `<div class="${SKELETON_CLASS.box}"${region} style="${cssText(node.style)}">${node.children.map(nodeHtml).join('')}</div>`;
}

/** HTML для скрипта заставки. Текста темы в нём нет: имена регионов — из реестра, размеры — числа. */
export function skeletonHtml(skeleton: WindowSkeleton): string {
	const root = skeleton.root === null ? '' : nodeHtml(skeleton.root);
	const bottomNav = skeleton.bottomNav ? `<div class="${SKELETON_CLASS.bottomNav}"></div>` : '';
	return `<div class="${SKELETON_CLASS.window}">${root}${bottomNav}</div>`;
}
