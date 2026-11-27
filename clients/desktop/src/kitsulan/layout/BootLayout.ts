// SPDX-License-Identifier: AGPL-3.0-or-later
// Заставка окна аккаунта при запуске (Ш5.4в3, Р166). Сборка вставляет этот модуль в
// `inline_scripts/boot-shell.js` (`rspack.config.mjs`, глобальное `KitsulanBootLayout`): заставка
// рисует пустые регионы тем же решателем, по тем же правилам маршрутов и той же раскладке, что
// скелет React и само окно, — раскладке последней применённой темы или по умолчанию.

import {viewportThemeWidth} from '@app/kitsulan/layout/FlexStyle';
import {readDeltas, readThemeWindow} from '@app/kitsulan/layout/LayoutMemory';
import {isWindowRoute} from '@app/kitsulan/layout/WindowRoutes';
import {skeletonHtml, windowSkeleton} from '@app/kitsulan/layout/WindowSkeleton';
import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument} from '@kitsulan/layout/src/LayoutTypes';

/** HTML пустого окна для маршрута; маршрут не окна аккаунта — `null`, заставки нет. */
export function windowHtml(pathname: string, phone: boolean): string | null {
	if (!isWindowRoute(pathname)) return null;
	const level = readThemeWindow()?.window ?? (defaultLayout as LayoutDocument).window;
	return skeletonHtml(
		windowSkeleton({pathname, phone, viewportWidth: viewportThemeWidth(), level, deltas: readDeltas()}),
	);
}
