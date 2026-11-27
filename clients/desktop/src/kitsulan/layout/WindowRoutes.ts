// SPDX-License-Identifier: AGPL-3.0-or-later
// Маршруты окна аккаунта для раскладки (Ш5.4в3, Р166): какой экран телефона, есть ли колонка каналов,
// видна ли нижняя навигация. Одни правила для окна, скелета React и скрипта заставки — поэтому без
// импортов приложения: скрипт заставки собирается из этого модуля при сборке.

import {HOME_PATH, isHomePath} from '@app/kitsulan/home/HomeRoutes';

export type WindowScreen = 'list' | 'chat' | 'home';

const ME = '/channels/@me';
const FAVORITES = '/channels/@favorites';
const BOOKMARKS = '/bookmarks';
const MENTIONS = '/mentions';
const NOTIFICATIONS = '/notifications';
const YOU = '/you';
/** Корень сообщества или личных: `/channels/<id>` — три части. */
const ROOT_SEGMENT_COUNT = 3;
const CHANNEL_SCOPES: ReadonlySet<string> = new Set(['@me', '@favorites']);
const BOTTOM_NAV_ROOTS: ReadonlySet<string> = new Set([HOME_PATH, ME, FAVORITES, NOTIFICATIONS, YOU]);

/** Первая часть после `/channels/`: id сообщества, `@me`, `@favorites`; не канал — `null`. */
function channelsRoot(pathname: string): string | null {
	return pathname.startsWith('/channels/') ? (pathname.split('/')[2] ?? '') : null;
}

function isRootPath(pathname: string): boolean {
	return pathname.split('/').length === ROOT_SEGMENT_COUNT;
}

/** Канал сообщества, личные или избранное. */
function isChannelPath(pathname: string): boolean {
	const root = channelsRoot(pathname);
	return root !== null && (!root.startsWith('@') || CHANNEL_SCOPES.has(root));
}

function isGuildPath(pathname: string): boolean {
	const root = channelsRoot(pathname);
	return root !== null && root !== '' && !root.startsWith('@');
}

/** Маршрут рисуется в окне аккаунта: рейл, колонка, страница, панель пользователя. */
export function isWindowRoute(pathname: string): boolean {
	return isHomePath(pathname) || isChannelPath(pathname) || pathname === BOOKMARKS || pathname === MENTIONS;
}

/** Экран телефона: главная, список (рейл и колонка — корень личных или сообщества) или страница. */
export function windowScreen(pathname: string): WindowScreen {
	if (isHomePath(pathname)) return 'home';
	if (pathname === ME || (isChannelPath(pathname) && isRootPath(pathname))) return 'list';
	return 'chat';
}

/** Колонка каналов или личных есть везде, кроме главной: она во всю ширину (Р174). */
export function windowHasSidebar(pathname: string): boolean {
	return !isHomePath(pathname);
}

/** Нижняя навигация телефона: корневые экраны и корень сообщества. */
export function bottomNavShown(pathname: string): boolean {
	return BOTTOM_NAV_ROOTS.has(pathname) || (isGuildPath(pathname) && isRootPath(pathname));
}
