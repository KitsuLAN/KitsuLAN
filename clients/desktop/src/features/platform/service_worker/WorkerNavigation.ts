// SPDX-License-Identifier: AGPL-3.0-or-later

const APP_NAVIGATION_EXACT_PATHS = new Set([
	'/',
	'/index.html',
	'/app',
	'/login',
	'/register',
	'/forgot',
	'/reset',
	'/recover',
	'/verify',
	'/authorize-ip',
	'/wasntme',
	'/pending',
	'/auth/sso/callback',
	'/bookmarks',
	'/mentions',
	'/notifications',
	'/you',
	'/report',
	'/connection-callback',
	'/__notfound',
	'/invite',
	'/theme',
]);

const APP_NAVIGATION_PREFIXES = ['/channels/', '/users/', '/invite/', '/theme/', '/migrate/'];

function normalizePathname(pathname: string): string {
	return pathname.length > 1 ? pathname.replace(/\/+$/, '') : pathname;
}

export function isAppNavigationPath(pathname: string): boolean {
	const normalizedPathname = normalizePathname(pathname);
	if (APP_NAVIGATION_EXACT_PATHS.has(normalizedPathname)) {
		return true;
	}
	return APP_NAVIGATION_PREFIXES.some((prefix) => normalizedPathname.startsWith(prefix));
}
