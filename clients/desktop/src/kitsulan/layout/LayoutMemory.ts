// SPDX-License-Identifier: AGPL-3.0-or-later
// Что раскладка помнит на этом устройстве (Ш5.4в3, Р163, Р166):
// - сдвиги ширины, которые задал человек, — по id региона;
// - раскладку окна последней применённой темы — по ней заставка и первый кадр приложения рисуют окно
//   сразу как надо, не дожидаясь библиотеки тем и разборщика KDL. Запись — под аккаунт: у другого
//   аккаунта свои темы, ему — раскладка по умолчанию до разбора.
// Без импортов приложения: модуль читает и скрипт заставки. Хранилище закрыто — помнить нечего.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import type {LevelLayout} from '@kitsulan/layout/src/LayoutTypes';
import {ACTIVE_ACCOUNT_STORAGE_KEY} from '@fluxer/desktop_ipc/src/StorageContract';

const DELTAS_KEY = 'kitsulan.layout.deltas.v1';
const THEME_WINDOW_KEY = 'kitsulan.layout.theme-window.v1';

/** Раскладка окна, которую дала тема. */
export interface ThemeWindow {
	readonly themeId: string;
	readonly window: LevelLayout;
}

interface ThemeWindowRecord extends ThemeWindow {
	readonly v: 1;
	readonly account: string;
}

function read(key: string): unknown {
	try {
		return JSON.parse(getProtectedLocalStorage()?.getItem(key) ?? 'null');
	} catch {
		return null;
	}
}

function write(key: string, value: unknown): void {
	try {
		if (value === null) getProtectedLocalStorage()?.removeItem(key);
		else getProtectedLocalStorage()?.setItem(key, JSON.stringify(value));
	} catch {
		// Хранилище закрыто: живёт до перезагрузки.
	}
}

function activeAccount(): string {
	try {
		return getProtectedLocalStorage()?.getItem(ACTIVE_ACCOUNT_STORAGE_KEY) ?? '';
	} catch {
		return '';
	}
}

export function readDeltas(): Map<string, number> {
	const parsed = read(DELTAS_KEY);
	if (typeof parsed !== 'object' || parsed === null) return new Map();
	return new Map(Object.entries(parsed).filter((entry): entry is [string, number] => typeof entry[1] === 'number'));
}

export function writeDeltas(deltas: ReadonlyMap<string, number>): void {
	write(DELTAS_KEY, Object.fromEntries(deltas));
}

/** Раскладка окна, которую тема дала этому аккаунту в прошлый раз; нет — по умолчанию. */
export function readThemeWindow(): ThemeWindow | null {
	const record = read(THEME_WINDOW_KEY) as Partial<ThemeWindowRecord> | null;
	if (
		typeof record !== 'object' ||
		record === null ||
		record.v !== 1 ||
		record.account !== activeAccount() ||
		typeof record.themeId !== 'string' ||
		typeof record.window?.desktop !== 'object'
	) {
		return null;
	}
	return {themeId: record.themeId, window: record.window};
}

/** Тема применила свою раскладку; `null` — действует раскладка по умолчанию. */
export function writeThemeWindow(theme: ThemeWindow | null): void {
	const record: ThemeWindowRecord | null =
		theme === null ? null : {v: 1, account: activeAccount(), themeId: theme.themeId, window: theme.window};
	write(THEME_WINDOW_KEY, record);
}
