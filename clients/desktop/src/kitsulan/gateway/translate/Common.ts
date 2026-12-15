// SPDX-License-Identifier: AGPL-3.0-or-later
// Общее для переводчиков: id, время, права.

import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {id} from '@app/kitsulan/rest/Convert';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {ThreadPermissionFlags} from '@fluxer/constants/src/ThreadPermissionUtils';
import {snowflakeToDate} from '@fluxer/snowflake/src/Snowflake';
import {Permission} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';

/** 0 у ядра — «нет»; у Fluxer это null. */
export const idOrNull = (value: bigint): string | null => (value === 0n ? null : id(value));

/** Миллисекунды Unix → ISO 8601. */
export const isoFromMs = (ms: bigint | number): string => new Date(Number(ms)).toISOString();

/** Время создания — из snowflake: эпоха и раскладка битов у ядра и у Fluxer одни. */
export const isoFromId = (value: bigint): string => snowflakeToDate(value).toISOString();

// Права ядра, у которых есть пара у Fluxer. Прав Fluxer без пары (реакции, вставка ссылок,
// закрепы и т. п.) роль не получает.
const PERMISSION_PAIRS: ReadonlyArray<readonly [Permission, bigint]> = [
	[Permission.ADMINISTRATOR, Permissions.ADMINISTRATOR],
	[Permission.VIEW_CHANNEL, Permissions.VIEW_CHANNEL],
	[Permission.MANAGE_GUILD, Permissions.MANAGE_GUILD],
	[Permission.MANAGE_CHANNELS, Permissions.MANAGE_CHANNELS],
	[Permission.MANAGE_ROLES, Permissions.MANAGE_ROLES],
	[Permission.CREATE_INVITE, Permissions.CREATE_INSTANT_INVITE],
	[Permission.KICK_MEMBERS, Permissions.KICK_MEMBERS],
	[Permission.BAN_MEMBERS, Permissions.BAN_MEMBERS],
	[Permission.SEND_MESSAGES, Permissions.SEND_MESSAGES],
	[Permission.MANAGE_MESSAGES, Permissions.MANAGE_MESSAGES],
	[Permission.ATTACH_FILES, Permissions.ATTACH_FILES],
	[Permission.READ_HISTORY, Permissions.READ_MESSAGE_HISTORY],
	[Permission.MENTION_EVERYONE, Permissions.MENTION_EVERYONE],
	[Permission.CHANGE_NICKNAME, Permissions.CHANGE_NICKNAME],
	[Permission.USE_ENTRANCE_SOUNDS, Permissions.USE_ENTRANCE_SOUNDS],
	[Permission.CHANGE_PROFILE, Permissions.CHANGE_PROFILE],
	[Permission.MANAGE_NICKNAMES, Permissions.MANAGE_NICKNAMES],
	[Permission.CONNECT, Permissions.CONNECT],
	[Permission.SPEAK, Permissions.SPEAK],
	[Permission.MUTE_MEMBERS, Permissions.MUTE_MEMBERS],
	[Permission.REQUEST_TO_SPEAK, Permissions.REQUEST_TO_SPEAK],
	[Permission.HOST_BROADCAST, Permissions.HOST_BROADCAST],
	[Permission.MODERATE_BROADCAST, Permissions.MODERATE_BROADCAST],
	[Permission.MANAGE_STAGE, Permissions.MANAGE_STAGE],
	[Permission.MOVE_MEMBERS, Permissions.MOVE_MEMBERS],
	// Голос (Ш7, Р256): камера у ядра своя (`VIDEO` — бит KitsuLAN у Fluxer), экран — `STREAM`.
	[Permission.VIDEO, Permissions.VIDEO],
	[Permission.STREAM, Permissions.STREAM],
	[Permission.USE_VAD, Permissions.USE_VAD],
	[Permission.DEAFEN_MEMBERS, Permissions.DEAFEN_MEMBERS],
	[Permission.ADD_REACTIONS, Permissions.ADD_REACTIONS],
	[Permission.PIN_MESSAGES, Permissions.PIN_MESSAGES],
	// Свои эмодзи и стикеры (Р292).
	[Permission.MANAGE_EXPRESSIONS, Permissions.MANAGE_EXPRESSIONS],
	// Релизы (Р307).
	[Permission.PUBLISH_FILES, Permissions.PUBLISH_FILES],
	// Трекер сообщества (Р357).
	[Permission.SHARE_TORRENTS, Permissions.SHARE_TORRENTS],
	// Подписки на новостные каналы (Р359).
	[Permission.MANAGE_WEBHOOKS, Permissions.MANAGE_WEBHOOKS],
	// Тайм-ауты (паритет 2.2) — с остальной модерацией сверх исключения и бана.
	...(KitsulanCapabilities.moderationExtras ? ([[Permission.MODERATE_MEMBERS, Permissions.MODERATE_MEMBERS]] as const) : []),
	// Журнал действий (паритет 2.1, Р363) — с вкладкой журнала.
	...(KitsulanCapabilities.auditLog ? ([[Permission.VIEW_AUDIT_LOG, Permissions.VIEW_AUDIT_LOG]] as const) : []),
	// Ветки (Р360) — только при включённых ветках: без них права веток Fluxer не показывает.
	...(KitsulanCapabilities.threads
		? ([
				[Permission.MANAGE_THREADS, ThreadPermissionFlags.MANAGE_THREADS],
				[Permission.CREATE_PUBLIC_THREADS, ThreadPermissionFlags.CREATE_PUBLIC_THREADS],
				[Permission.CREATE_PRIVATE_THREADS, ThreadPermissionFlags.CREATE_PRIVATE_THREADS],
				[Permission.SEND_MESSAGES_IN_THREADS, ThreadPermissionFlags.SEND_MESSAGES_IN_THREADS],
			] as const)
		: []),
];

/** Право Fluxer для права ядра; без пары — undefined: такое право интерфейс Fluxer не показывает. */
export function fluxerPermission(bit: Permission): bigint | undefined {
	return PERMISSION_PAIRS.find(([core]) => core === bit)?.[1];
}

/** Права Fluxer, у которых есть пара у ядра: только их показывают редакторы ролей и каналов. */
export const SUPPORTED_PERMISSIONS: bigint = PERMISSION_PAIRS.reduce((mask, [, fluxer]) => mask | fluxer, 0n);

/** Маска Fluxer (десятичная строка или число) → маска ядра; права без пары отбрасываются. */
export function corePermissions(mask: unknown): bigint {
	let fluxer: bigint;
	try {
		fluxer = typeof mask === 'bigint' ? mask : BigInt(typeof mask === 'number' || typeof mask === 'string' ? mask : 0);
	} catch {
		fluxer = 0n;
	}
	let result = 0n;
	for (const [bit, flag] of PERMISSION_PAIRS) {
		if ((fluxer & flag) === flag) result |= 1n << BigInt(bit);
	}
	return result;
}

/**
 * Маска прав ядра (бит — номер `Permission`) → маска Fluxer десятичной строкой. Список участников
 * канала у ядра видит каждый, кому виден канал (Р76); у Fluxer на это своё право
 * `VIEW_CHANNEL_MEMBERS` — оно идёт вместе с `VIEW_CHANNEL` и в редакторе прав не показывается. Так же
 * `CREATE_EXPRESSIONS` идёт вместе с `MANAGE_EXPRESSIONS` (Р292).
 */
export function permissions(mask: bigint): string {
	let result = 0n;
	for (const [bit, fluxer] of PERMISSION_PAIRS) {
		if (((mask >> BigInt(bit)) & 1n) === 1n) result |= fluxer;
	}
	if ((result & Permissions.VIEW_CHANNEL) !== 0n) result |= Permissions.VIEW_CHANNEL_MEMBERS;
	// Добавлять эмодзи и стикеры у Fluxer — своё право; у ядра оно одно с управлением (Р292).
	if ((result & Permissions.MANAGE_EXPRESSIONS) !== 0n) result |= Permissions.CREATE_EXPRESSIONS;
	return result.toString();
}
