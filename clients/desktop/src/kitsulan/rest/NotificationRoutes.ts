// SPDX-License-Identifier: AGPL-3.0-or-later
// Уведомления и вид списка каналов: `PATCH /users/@me/guilds/:guild_id/settings` Fluxer →
// `SettingsService.SetNotificationSettings`, по команде на изменившуюся строку (шаг 5.2в).

import {coreLevel, guildSettings} from '@app/kitsulan/gateway/translate/Settings';
import {snowflake} from '@app/kitsulan/rest/Convert';
import {mutate} from '@app/kitsulan/rest/Mutations';
import {
	type BridgeGateway,
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import type {MessageInitShape} from '@bufbuild/protobuf';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {FAVORITES_GUILD_ID, ME} from '@fluxer/constants/src/AppConstants';
import {ChannelOverrideFlags} from '@fluxer/constants/src/ThreadConstants';
import {
	NotificationLevel,
	type NotificationSettings,
	SetNotificationSettingsRequestSchema,
	SetNotificationSettingsResponseSchema,
} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

type Body = Readonly<Record<string, unknown>>;
type Change = MessageInitShape<typeof SetNotificationSettingsRequestSchema>;

/** Поля строки, которые сравниваются и пишутся целиком (строка — одна настройка, Р23). */
interface RowValues {
	level: NotificationLevel;
	muted: boolean;
	mutedUntilMs: bigint;
	suppressEveryone: boolean;
	suppressRoles: boolean;
	hideNewPosts: boolean;
	unreadBadges: NotificationLevel;
	hideMutedChannels: boolean;
	collapsed: boolean;
}

const DEFAULT_VALUES: RowValues = {
	level: NotificationLevel.UNSPECIFIED,
	muted: false,
	mutedUntilMs: 0n,
	suppressEveryone: false,
	suppressRoles: false,
	hideNewPosts: false,
	unreadBadges: NotificationLevel.UNSPECIFIED,
	hideMutedChannels: false,
	collapsed: false,
};

const valuesOf = (row: NotificationSettings | undefined): RowValues =>
	row === undefined
		? {...DEFAULT_VALUES}
		: {
				level: row.level,
				muted: row.muted,
				mutedUntilMs: row.mutedUntilMs,
				suppressEveryone: row.suppressEveryone,
				suppressRoles: row.suppressRoles,
				hideNewPosts: row.hideNewPosts ?? false,
				unreadBadges: row.unreadBadges ?? (row.hideUnreadBadge ? NotificationLevel.MENTIONS : NotificationLevel.UNSPECIFIED),
				hideMutedChannels: row.hideMutedChannels,
				collapsed: row.collapsed,
			};

const sameValues = (a: RowValues, b: RowValues): boolean =>
	(Object.keys(a) as Array<keyof RowValues>).every((key) => a[key] === b[key]);

/**
 * Поля Fluxer, которых у ядра нет: пуш на телефон (`mobile_push`, спрятан до пушей — Capabilities)
 * и заглушение событий сообщества (событий нет). Пришли — 501 на весь запрос.
 */
const GUILD_FIELDS = new Set([
	'message_notifications',
	'muted',
	'mute_config',
	'suppress_everyone',
	'suppress_roles',
	'unread_badges',
	'hide_muted_channels',
]);

class BadField extends Error {
	constructor(readonly field: string) {
		super(field);
	}
}

function flag(value: unknown, field: string): boolean {
	if (typeof value !== 'boolean') throw new BadField(field);
	return value;
}

function level(value: unknown, field: string): NotificationLevel {
	const result = coreLevel(value);
	if (result === undefined) throw new BadField(field);
	return result;
}

/** Конец заглушения: ISO → мс; null или нет конца — 0, «пока не включат». */
function mutedUntil(value: unknown, field: string): bigint {
	if (value === null || value === undefined) return 0n;
	const end = (value as {end_time?: unknown}).end_time;
	if (end === null || end === undefined) return 0n;
	const ms = typeof end === 'string' ? Date.parse(end) : Number.NaN;
	if (Number.isNaN(ms)) throw new BadField(field);
	return BigInt(ms);
}

function badgeLevel(value: unknown): NotificationLevel {
	return value == null ? NotificationLevel.UNSPECIFIED : level(value, 'unread_badges');
}

const notSupported = (request: BridgeRequest, what: string) =>
	fluxerError(request.method, request.path, 501, APIErrorCodes.NOT_IMPLEMENTED, `У KitsuLAN этого нет: ${what}`);

/** Строка гильдии из полей запроса поверх известной сессии. */
function guildValues(body: Body, known: RowValues): RowValues {
	const next = {...known};
	if ('message_notifications' in body) next.level = level(body.message_notifications, 'message_notifications');
	if ('muted' in body) next.muted = flag(body.muted, 'muted');
	if ('mute_config' in body) next.mutedUntilMs = mutedUntil(body.mute_config, 'mute_config');
	if ('suppress_everyone' in body) next.suppressEveryone = flag(body.suppress_everyone, 'suppress_everyone');
	if ('suppress_roles' in body) next.suppressRoles = flag(body.suppress_roles, 'suppress_roles');
	if ('hide_muted_channels' in body) next.hideMutedChannels = flag(body.hide_muted_channels, 'hide_muted_channels');
	if ('unread_badges' in body) next.unreadBadges = badgeLevel(body.unread_badges);
	return next;
}

/** Переопределения каналов Fluxer — объект по id или список. */
function overridesOf(value: unknown): Map<string, Record<string, unknown>> {
	if (value === null || value === undefined) return new Map();
	const list = Array.isArray(value) ? value : Object.values(value as object);
	const result = new Map<string, Record<string, unknown>>();
	for (const item of list as Array<Record<string, unknown> | null>) {
		if (item === null || typeof item.channel_id !== 'string') throw new BadField('channel_overrides');
		result.set(item.channel_id, item);
	}
	return result;
}

function channelValues(override: Record<string, unknown>, known: RowValues): RowValues {
	const next = {...known};
	if ('message_notifications' in override) {
		next.level = level(override.message_notifications, 'channel_overrides.message_notifications');
	}
	if ('muted' in override) next.muted = flag(override.muted, 'channel_overrides.muted');
	if ('mute_config' in override) {
		next.mutedUntilMs = mutedUntil(override.mute_config, 'channel_overrides.mute_config');
	}
	if ('collapsed' in override) next.collapsed = flag(override.collapsed, 'channel_overrides.collapsed');
	if ('flags' in override) {
		if (typeof override.flags !== 'number' || !Number.isInteger(override.flags)) throw new BadField('channel_overrides.flags');
		next.hideNewPosts = (override.flags & ChannelOverrideFlags.NEW_FORUM_THREADS_OFF) !== 0;
	}
	if ('unread_badges' in override) next.unreadBadges = badgeLevel(override.unread_badges);
	return next;
}

/**
 * Изменения строк: гильдия — из полей запроса; каналы — из `channel_overrides` целиком (Fluxer шлёт
 * все), канал, которого в нём больше нет, возвращается к умолчанию. Канал, которого сессия не знает
 * (удалён, чужой), пропускается: менять нечего. Строки без отличий от известных не шлются.
 */
function changesOf(request: BridgeRequest, gateway: BridgeGateway, guildId: bigint, body: Body): Array<Change> {
	const rows = new Map(
		gateway
			.translateContext()
			.notifications(guildId)
			.map((row) => [row.channelId, row]),
	);
	const targets = new Map<bigint, RowValues>();
	const guildKeys = Object.keys(body).filter((key) => GUILD_FIELDS.has(key));
	if (guildKeys.length > 0) {
		// Строки «все личные каналы» у ядра нет: уведомления — у каждого канала (Р52).
		if (guildId === 0n) throw notSupported(request, 'настройки всех личных каналов сразу');
		targets.set(0n, guildValues(body, valuesOf(rows.get(0n))));
	}
	if ('channel_overrides' in body) {
		const overrides = overridesOf(body.channel_overrides);
		for (const [channelIdText, override] of overrides) {
			const channelId = snowflake(channelIdText);
			if (gateway.guildOf(channelId) !== guildId) continue;
			targets.set(channelId, channelValues(override, valuesOf(rows.get(channelId))));
		}
		for (const channelId of rows.keys()) {
			// Закрытые ЛС и временно недоступные каналы сохраняют свои настройки.
			if (channelId !== 0n && !targets.has(channelId) && gateway.guildOf(channelId) === guildId) {
				targets.set(channelId, {...DEFAULT_VALUES});
			}
		}
	}
	const issuedAtMs = BigInt(Date.now());
	const changes: Array<Change> = [];
	for (const [channelId, values] of targets) {
		if (sameValues(values, valuesOf(rows.get(channelId)))) continue;
		changes.push({
			guildId,
			channelId,
			issuedAtMs,
			...values,
			hideUnreadBadge: channelId === 0n && values.unreadBadges === NotificationLevel.MENTIONS,
		});
	}
	return changes;
}

function guildIdOf(request: BridgeRequest): bigint {
	const param = request.params.guild_id;
	if (param === ME) return 0n;
	// Избранное Fluxer — его собственная подборка каналов, у ядра её нет.
	if (param === FAVORITES_GUILD_ID) throw notSupported(request, 'настройки уведомлений избранного');
	const guildId = snowflake(param);
	if (guildId === 0n) {
		throw fluxerError(request.method, request.path, 404, APIErrorCodes.UNKNOWN_GUILD, 'Гильдия не найдена');
	}
	return guildId;
}

export const NOTIFICATION_ROUTES: ReadonlyArray<Route> = [
	/**
	 * Ответ — настройки гильдии после запроса, как их видит сессия. Строка не применилась (у ядра
	 * новее) — Fluxer получает настройки гильдии и событием, иначе показывал бы своё.
	 */
	route('PATCH', '/users/@me/guilds/:guild_id/settings', async (request) => {
		const gateway = requireGateway(request);
		const guildId = guildIdOf(request);
		const body = (request.body ?? {}) as Body;
		const unknown = Object.keys(body).filter((key) => !GUILD_FIELDS.has(key) && key !== 'channel_overrides');
		if (unknown.length > 0) throw notSupported(request, unknown.join(', '));
		let changes: Array<Change>;
		try {
			changes = changesOf(request, gateway, guildId, body);
		} catch (error) {
			if (!(error instanceof BadField)) throw error;
			const message = 'Неверное значение настройки';
			throw fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, message, [
				{path: error.field, message},
			]);
		}
		const responses = await Promise.all(
			changes.map((change) =>
				mutate(
					request,
					'setNotificationSettings',
					SetNotificationSettingsRequestSchema,
					change,
					SetNotificationSettingsResponseSchema,
				),
			),
		);
		for (const response of responses) {
			if (response.settings !== undefined) gateway.notificationSettingsObserved(response.settings);
		}
		if (responses.some((response) => !response.applied)) gateway.refreshNotificationSettings(guildId);
		return guildSettings(guildId, gateway.translateContext().notifications(guildId));
	}),
];
