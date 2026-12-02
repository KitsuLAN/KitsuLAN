// SPDX-License-Identifier: AGPL-3.0-or-later
// Отдаёт ли адрес страницы свой инстанс. В браузере — да: веб-клиент раздаёт сам край инстанса (Р279),
// dev-сервер проксирует ядро. В собранном приложении Tauri клиент внутри приложения (Р330), а адрес
// страницы — `tauri://localhost` (macOS) или `http(s)://tauri.localhost` (Windows): инстанса там нет,
// его адрес человек вводит сам (экран «Адрес сервера» оболочки).

/** Адрес страницы — инстанс, в который можно входить. */
export function pageServesInstance(): boolean {
	if (!('__TAURI_INTERNALS__' in window)) return true;
	const {protocol, hostname} = window.location;
	return (protocol === 'http:' || protocol === 'https:') && hostname !== 'tauri.localhost';
}
