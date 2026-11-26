// SPDX-License-Identifier: AGPL-3.0-or-later
/**
 * Чего ядро KitsuLAN пока не умеет (Р58, Р62): фичи Fluxer, которые не вырезаны, а спрятаны до
 * своих команд. Точки входа проверяют флаг здесь; позже флаги придут из GetInstanceInfo.
 */
export const KitsulanCapabilities = {
	/** Жалобы администраторам инстанса. */
	reports: false,
	/** Список участников сбоку от канала: нужна своя лента участников в ядре (Р67). */
	memberList: false,
	/** Файлы в сообщениях: загрузка блобов в Ambershard — Ш6 (Р67); текст отправляется и так. */
	attachments: false,
	/** Закладки на сообщения (Р58 «может появиться» — пока спрятаны). */
	savedMessages: false,
	/** Предложения скачать приложение: у Fluxer — его собственные, наши — с оболочкой Tauri (Ш5.5). */
	appDownloads: false,
} as const;
