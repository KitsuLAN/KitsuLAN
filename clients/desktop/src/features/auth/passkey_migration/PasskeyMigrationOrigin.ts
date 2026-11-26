// SPDX-License-Identifier: AGPL-3.0-or-later

// KitsuLAN: переезда домена Fluxer нет (domain_migration удалена), страница — никогда не «новый» домен.
export function isPasskeyMigrationOrigin(): boolean {
	return false;
}

// KitsuLAN: ключей, сохранённых для старого домена Fluxer, у нас нет.
export function legacyPasskeyHost(): string | null {
	return null;
}

export function rpIdMatchesPage(rpId: string, hostname: string = window.location.hostname): boolean {
	const host = hostname.toLowerCase();
	const normalizedRpId = rpId.toLowerCase();
	return host === normalizedRpId || host.endsWith(`.${normalizedRpId}`);
}
