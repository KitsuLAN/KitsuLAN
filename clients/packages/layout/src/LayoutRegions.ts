// SPDX-License-Identifier: AGPL-3.0-or-later
// Регионы уровней (Р164): имена реестров компонентов. Неизвестный регион — заглушка, а не ошибка;
// без обязательного раскладка не работает — остаётся прежняя.

import type {LayoutLevel} from './LayoutTypes';

export const WINDOW_REGIONS = ['guild-rail', 'sidebar', 'content', 'nagbars', 'user-area'] as const;
export const SHELL_REGIONS = ['instances', 'tabs', 'windows'] as const;

export type WindowRegion = (typeof WINDOW_REGIONS)[number];
export type ShellRegion = (typeof SHELL_REGIONS)[number];

export const LEVEL_REGIONS: Readonly<Record<LayoutLevel, ReadonlyArray<string>>> = {
	window: WINDOW_REGIONS,
	shell: SHELL_REGIONS,
};

/** Без них уровень не работает: некуда вывести страницу или окна аккаунтов. */
export const REQUIRED_REGIONS: Readonly<Record<LayoutLevel, ReadonlyArray<string>>> = {
	window: ['content'],
	shell: ['windows'],
};
