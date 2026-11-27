// SPDX-License-Identifier: AGPL-3.0-or-later
// Адрес главной инстанса (Р174): своя страница во всю ширину — домик вверху рейла, «Главная» в нижней
// навигации телефона; облачко рядом — личные.

export const HOME_PATH = '/home';

export function isHomePath(pathname: string): boolean {
	return pathname === HOME_PATH;
}
