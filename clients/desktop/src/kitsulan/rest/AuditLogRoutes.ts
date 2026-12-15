// SPDX-License-Identifier: AGPL-3.0-or-later
// Журнал действий сообщества (паритет 2.1, Р363): REST Fluxer `GET /guilds/:id/audit-logs` →
// `GuildService.ListAuditLog`. Ядро пишет поля в своих терминах (`role_ids`, маски прав ядра, вид канала
// именем); здесь они становятся ключами и значениями Fluxer — их читает вкладка «Журнал действий».

import {isoFromMs, permissions} from '@app/kitsulan/gateway/translate/Common';
import {channelType} from '@app/kitsulan/gateway/translate/Guild';
import {userCard} from '@app/kitsulan/gateway/translate/User';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {ChannelOverwriteTypes, ChannelTypes, WebhookTypes} from '@fluxer/constants/src/ChannelConstants';
import {
	ContentWarningLevel,
	GuildFeatures,
	GuildMFALevel,
	GuildSplashCardAlignment,
	GuildVerificationLevel,
	SystemChannelFlags,
} from '@fluxer/constants/src/GuildConstants';
import {MessageNotifications} from '@fluxer/constants/src/NotificationConstants';
import {
	AuditAction,
	type AuditChange,
	type AuditEntry,
	ChannelKind,
	OverwriteTarget,
} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';

type Json = string | number | boolean | null | ReadonlyArray<Json> | {readonly [key: string]: Json};
type Translate = (value: Json) => Json;

/** Id из JSON ядра: большие — строкой, 0 — нет. */
const idValue: Translate = (value) =>
	value === 0 || value === '0' || value === null ? null : typeof value === 'number' ? String(value) : value;

const idList: Translate = (value) => (Array.isArray(value) ? value.map((item) => idValue(item as Json)) : value);

/** Маска прав ядра → маска Fluxer строкой. */
const mask: Translate = (value) =>
	typeof value === 'number' || typeof value === 'string' ? permissions(BigInt(value)) : value;

const msIso: Translate = (value) => (typeof value === 'number' && value > 0 ? isoFromMs(value) : null);

/** Вид канала именем (`text`) → тип Fluxer. */
const channelKindValue: Translate = (value) => {
	if (typeof value !== 'string') return value;
	const kind = ChannelKind[value.toUpperCase() as keyof typeof ChannelKind];
	return kind === undefined ? null : channelType(kind);
};

const THREAD_TYPES: Readonly<Record<string, number>> = {
	public: ChannelTypes.PUBLIC_THREAD,
	private: ChannelTypes.PRIVATE_THREAD,
	news: ChannelTypes.ANNOUNCEMENT_THREAD,
};

const SPLASH_ALIGNMENTS: Readonly<Record<string, number>> = {
	center: GuildSplashCardAlignment.CENTER,
	left: GuildSplashCardAlignment.LEFT,
	right: GuildSplashCardAlignment.RIGHT,
};

const VERIFICATION_LEVELS: Readonly<Record<string, number>> = {
	none: GuildVerificationLevel.NONE,
	low: GuildVerificationLevel.LOW,
	medium: GuildVerificationLevel.MEDIUM,
	high: GuildVerificationLevel.HIGH,
};

/** Уведомления по умолчанию: у Fluxer два уровня — как в переводе сообщества (`Guild.ts`). */
const notificationLevel: Translate = (value) =>
	value === 'mentions' || value === 'none' ? MessageNotifications.ONLY_MENTIONS : MessageNotifications.ALL_MESSAGES;

/** Поле ядра → ключ Fluxer и перевод значения; без записи — как есть. */
const KEYS: Readonly<Record<string, readonly [string, Translate?]>> = {
	parent_id: ['parent_id', idValue],
	owner_id: ['owner_id', idValue],
	system_channel_id: ['system_channel_id', idValue],
	// Системный и AFK-канал (паритет 2.3, Р364).
	suppress_join_notices: [
		'system_channel_flags',
		(value) => (value === true ? SystemChannelFlags.SUPPRESS_JOIN_NOTIFICATIONS : 0),
	],
	afk_channel_id: ['afk_channel_id', idValue],
	afk_timeout_s: ['afk_timeout'],
	channel_id: ['channel_id', idValue],
	creator_id: ['creator_id', idValue],
	moderator_id: ['moderator_id', idValue],
	kind: ['type', channelKindValue],
	thread_kind: ['type', (value) => (typeof value === 'string' ? (THREAD_TYPES[value] ?? null) : value)],
	slowmode_ms: [
		'rate_limit_per_user',
		(value) => (typeof value === 'number' ? Math.round(value / 1000) : value),
	],
	auto_archive_minutes: ['auto_archive_duration'],
	permissions: ['permissions', mask],
	allow: ['allow', mask],
	deny: ['deny', mask],
	nickname: ['nick', (value) => (value === '' ? null : value)],
	role_ids: ['roles', idList],
	voice_mute: ['mute'],
	voice_deaf: ['deaf'],
	timeout_until_ms: ['communication_disabled_until', msIso],
	expires_at_ms: ['expires_at', msIso],
	// Картинки — hex BLAKE3: вкладке важно, появилась, сменилась или убрана.
	icon_blake3: ['icon_hash'],
	banner_blake3: ['banner_hash'],
	splash_blake3: ['splash_hash'],
	embed_splash_blake3: ['embed_splash_hash'],
	default_notification_level: ['default_message_notifications', notificationLevel],
	splash_card_alignment: [
		'splash_card_alignment',
		(value) => (typeof value === 'string' ? (SPLASH_ALIGNMENTS[value] ?? null) : value),
	],
	banned_at_ms: ['banned_at', msIso],
	// Предупреждение о содержимом сообщества и канала (Р364).
	content_warning: [
		'content_warning_level',
		(value) => (value === true ? ContentWarningLevel.CONTENT_WARNING : ContentWarningLevel.INHERIT),
	],
	content_warning_text: ['content_warning_text', (value) => (value === '' ? null : value)],
	verification_level: [
		'verification_level',
		(value) => (typeof value === 'string' ? (VERIFICATION_LEVELS[value] ?? null) : value),
	],
	// Свой адрес сообщества (Р364).
	vanity_code: ['vanity_url_code'],
	second_factor_required: [
		'mfa_level',
		(value) => (value === true ? GuildMFALevel.ELEVATED : GuildMFALevel.NONE),
	],
};

function parse(json: string): Json | undefined {
	if (json === '') return undefined;
	try {
		return JSON.parse(json) as Json;
	} catch {
		return undefined;
	}
}

// Флаги сообщества, которые у Fluxer — его возможности (`features`): вкладка ищет их в списках «было» и «стало».
const FEATURE_FLAGS: Readonly<Record<string, string>> = {
	invites_paused: GuildFeatures.INVITES_DISABLED,
	detached_banner: GuildFeatures.DETACHED_BANNER,
	hide_owner_crown: GuildFeatures.HIDE_OWNER_CROWN,
	flexible_channel_names: GuildFeatures.TEXT_CHANNEL_FLEXIBLE_NAMES,
	member_dms_disabled: GuildFeatures.MEMBER_DMS_DISABLED,
	allow_emoji_cloning: GuildFeatures.CLONE_EMOJI_ENABLED,
	allow_sticker_cloning: GuildFeatures.CLONE_STICKER_ENABLED,
};

function features(changes: ReadonlyArray<AuditChange>) {
	const flags = changes.filter((source) => FEATURE_FLAGS[source.key] !== undefined);
	if (flags.length === 0) return [];
	const on = (json: string) => parse(json) === true;
	return [
		{
			key: 'features',
			old_value: flags.filter((flag) => on(flag.oldJson)).map((flag) => FEATURE_FLAGS[flag.key]),
			new_value: flags.filter((flag) => on(flag.newJson)).map((flag) => FEATURE_FLAGS[flag.key]),
		},
	];
}

function changes(source: ReadonlyArray<AuditChange>) {
	return [...source.filter((item) => FEATURE_FLAGS[item.key] === undefined).map(change), ...features(source)];
}

function change(source: AuditChange) {
	const [key, translate] = KEYS[source.key] ?? [source.key];
	const read = (json: string) => {
		const value = parse(json);
		return value === undefined ? undefined : translate !== undefined ? translate(value) : value;
	};
	const oldValue = read(source.oldJson);
	const newValue = read(source.newJson);
	return {
		key,
		...(oldValue !== undefined && {old_value: oldValue}),
		...(newValue !== undefined && {new_value: newValue}),
	};
}

const OVERWRITE_ACTIONS = new Set([
	AuditAction.CHANNEL_OVERWRITE_CREATE,
	AuditAction.CHANNEL_OVERWRITE_UPDATE,
	AuditAction.CHANNEL_OVERWRITE_DELETE,
]);
const THREAD_ACTIONS = new Set([AuditAction.THREAD_CREATE, AuditAction.THREAD_UPDATE, AuditAction.THREAD_DELETE]);
const INVITE_ACTIONS = new Set([AuditAction.INVITE_CREATE, AuditAction.INVITE_DELETE]);
export const WEBHOOK_ACTIONS = new Set([AuditAction.WEBHOOK_CREATE, AuditAction.WEBHOOK_UPDATE, AuditAction.WEBHOOK_DELETE]);

/** Подробности записи в форме Fluxer: только то, что есть. */
function options(entry: AuditEntry): Record<string, string | number | boolean> {
	const source = entry.options;
	if (source === undefined) return {};
	const result: Record<string, string | number | boolean> = {};
	if (source.channelId !== 0n) result.channel_id = id(source.channelId);
	if (source.count > 0) result.count = source.count;
	if (source.deleteMessageS > 0) result.delete_message_seconds = source.deleteMessageS;
	if (source.messageId !== 0n) result.message_id = id(source.messageId);
	if (source.roleName !== '') result.role_name = source.roleName;
	if (WEBHOOK_ACTIONS.has(entry.action)) {
		result.type = source.incomingWebhook ? WebhookTypes.INCOMING : WebhookTypes.CHANNEL_FOLLOWER;
		if (source.webhookUrlRotated) result.webhook_url_rotated = true;
	} else if (OVERWRITE_ACTIONS.has(entry.action)) {
		const member = source.overwriteTarget === OverwriteTarget.MEMBER;
		result.type = member ? ChannelOverwriteTypes.MEMBER : ChannelOverwriteTypes.ROLE;
		result.id = id(source.overwriteTargetId);
	} else if (THREAD_ACTIONS.has(entry.action)) {
		result.type = source.privateThread ? ChannelTypes.PRIVATE_THREAD : ChannelTypes.PUBLIC_THREAD;
	} else if (source.channelKind !== ChannelKind.UNSPECIFIED) {
		result.type = channelType(source.channelKind);
	}
	if (INVITE_ACTIONS.has(entry.action)) {
		if (source.inviterId !== 0n) result.inviter_id = id(source.inviterId);
		result.max_age = source.expiresInS;
		result.max_uses = source.maxUses;
		result.temporary = source.temporary;
	}
	return result;
}

/** Запись журнала в форме Fluxer. Цель инвайта — его код. */
export function auditEntry(entry: AuditEntry) {
	const target = INVITE_ACTIONS.has(entry.action) ? (entry.options?.inviteCode ?? null) : entry.targetId;
	const extra = options(entry);
	const fields = changes(entry.changes);
	// Снимок имени из конкретной записи, в том числе для ранних записей Р408 без изменений.
	if (WEBHOOK_ACTIONS.has(entry.action) && entry.options?.incomingWebhook && entry.targetName && !fields.some((field) => field.key === 'name')) {
		fields.push(entry.action === AuditAction.WEBHOOK_DELETE
			? {key: 'name', old_value: entry.targetName}
			: {key: 'name', new_value: entry.targetName});
	}
	return {
		id: id(entry.entryId),
		action_type: entry.action,
		user_id: entry.actorId !== 0n ? id(entry.actorId) : null,
		target_id: typeof target === 'bigint' ? (target !== 0n ? id(target) : null) : target,
		...(entry.reason !== '' && {reason: entry.reason}),
		...(Object.keys(extra).length > 0 && {options: extra}),
		...(fields.length > 0 && {changes: fields}),
	};
}

/**
 * Подписки на новостные каналы (Р359) у Fluxer — вебхуки подписчика: вкладка берёт их имена из `webhooks`.
 * Имя — представление на момент действия («Сообщество #канал»).
 */
function webhooks(guildId: bigint, entries: ReadonlyArray<AuditEntry>) {
	const seen = new Map<bigint, AuditEntry>();
	for (const entry of entries) if (WEBHOOK_ACTIONS.has(entry.action) && !seen.has(entry.targetId)) seen.set(entry.targetId, entry);
	return [...seen.values()].map((entry) => ({
		id: id(entry.targetId),
		type: entry.options?.incomingWebhook ? WebhookTypes.INCOMING : WebhookTypes.CHANNEL_FOLLOWER,
		guild_id: id(guildId),
		channel_id: entry.options !== undefined && entry.options.channelId !== 0n ? id(entry.options.channelId) : null,
		name: entry.targetName,
		avatar_hash: null,
	}));
}

/** Число из строки запроса: нет — 0. */
function count(request: BridgeRequest, field: string): number {
	const raw = request.query.get(field);
	if (raw === null || raw === '') return 0;
	const value = Number(raw);
	if (!Number.isInteger(value) || value < 0) throw invalidField(request, field);
	return value;
}

const snowflakeOf = (request: BridgeRequest, field: string): bigint => {
	const raw = request.query.get(field);
	return raw === null || raw === '' ? 0n : snowflake(raw);
};

export const AUDIT_LOG_ROUTES: ReadonlyArray<Route> = [
	/** Страница журнала: `limit` (до 100), `before` (id записи), `user_id` (кто), `action_type` (вид). */
	route('GET', '/guilds/:guild_id/audit-logs', async (request) => {
		const guildId = snowflake(request.params.guild_id);
		const response = await request.api.guild.listAuditLog(
			{
				guildId,
				beforeId: snowflakeOf(request, 'before'),
				actorId: snowflakeOf(request, 'user_id'),
				action: count(request, 'action_type') as AuditAction,
				limit: count(request, 'limit'),
			},
			{signal: request.signal},
		);
		return {
			audit_log_entries: response.entries.map(auditEntry),
			users: response.users.map(userCard),
			webhooks: webhooks(guildId, response.entries),
		};
	}),
];
