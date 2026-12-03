// SPDX-License-Identifier: AGPL-3.0-or-later
// Короткие ссылки (Р337, Р340). `/d/<код>` — код входа с другого устройства или ответа ключа через ядро:
// ядро ищет код и переадресует туда, где его ждут (`KitsulanWeb.LinkController`).

/** Короткая ссылка на код: `https://chat.example` и `ABCDEFGHJKMN` → `https://chat.example/d/ABCDEFGHJKMN`. */
export function codeLink(instanceUrl: string, code: string): string {
	return `${new URL(instanceUrl).origin}/d/${encodeURIComponent(code)}`;
}
