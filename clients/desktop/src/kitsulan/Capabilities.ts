// SPDX-License-Identifier: AGPL-3.0-or-later
/**
 * Чего ядро KitsuLAN пока не умеет (Р58, Р62): фичи Fluxer, которые не вырезаны, а спрятаны до
 * своих команд. Точки входа проверяют флаг здесь; позже флаги придут из GetInstanceInfo.
 */
export const KitsulanCapabilities = {
	/** Жалобы администраторам инстанса. */
	reports: false,
} as const;
