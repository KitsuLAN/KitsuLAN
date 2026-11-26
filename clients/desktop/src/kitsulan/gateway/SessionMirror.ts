// SPDX-License-Identifier: AGPL-3.0-or-later

import type {GuildCounts, MemberRequest, TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import type {Event, Ready} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {Channel} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {NotificationSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

/**
 * Память сессии для переводчика: события ядра частичные (участник без карточки, одна строка
 * настроек, канал без прав категории), а Fluxer ждёт целое. Здесь — только то, что нужно для
 * перевода; хранилища Fluxer по-прежнему его забота.
 */
export class SessionMirror {
	private selfId = 0n;
	private readonly users = new Map<bigint, User>();
	private readonly channels = new Map<bigint, Channel>();
	private readonly directChannels = new Set<bigint>();
	private readonly notifications = new Map<bigint, Map<bigint, NotificationSettings>>();
	private readonly requests = new Map<bigint, MemberRequest>();
	private readonly counts = new Map<bigint, GuildCounts>();
	private nextNonce = 1n;

	context(nowMs: number): TranslateContext {
		return {
			selfId: this.selfId,
			nowMs,
			user: (userId) => this.users.get(userId),
			channel: (channelId) => this.channels.get(channelId),
			children: (categoryId) => [...this.channels.values()].filter((channel) => channel.parentId === categoryId),
			notifications: (guildId) => [...(this.notifications.get(guildId)?.values() ?? [])],
			memberRequest: (nonce) => this.requests.get(nonce),
			guildCounts: (guildId) => this.counts.get(guildId),
		};
	}

	/** Гильдия канала: 0n — личный канал; undefined — сессия такого канала не знает. */
	guildOf(channelId: bigint): bigint | undefined {
		if (this.directChannels.has(channelId)) return 0n;
		return this.channels.get(channelId)?.guildId;
	}

	/** Люди из ответа команды (история, догонка): события о них потом придут без карточки. */
	observeUsers(users: ReadonlyArray<User>): void {
		for (const user of users) this.rememberUser(user);
	}

	/** Запрос участников: свой nonce для ядра, nonce Fluxer — для ответа. */
	openMemberRequest(nonce: string | undefined): bigint {
		const own = this.nextNonce;
		this.nextNonce += 1n;
		this.requests.set(own, {nonce, chunkIndex: 0});
		return own;
	}

	clear(): void {
		this.selfId = 0n;
		this.users.clear();
		this.channels.clear();
		this.directChannels.clear();
		this.notifications.clear();
		this.requests.clear();
		this.counts.clear();
	}

	/** Новая сессия: прошлое забыто, как и в хранилищах Fluxer после READY. */
	observeReady(ready: Ready): void {
		this.clear();
		if (ready.user !== undefined) {
			this.selfId = ready.user.userId;
			this.rememberUser(ready.user);
		}
		for (const user of ready.users) this.rememberUser(user);
		for (const snapshot of ready.guilds) {
			for (const channel of snapshot.channels) this.channels.set(channel.channelId, channel);
			this.rememberCounts(snapshot.guild?.guildId, snapshot.memberCount, snapshot.onlineCount);
		}
		for (const channel of ready.directChannels) this.directChannels.add(channel.channelId);
		for (const row of ready.notificationSettings) this.rememberNotification(row);
	}

	/** Запомнить, что принесло событие, — после перевода: переводчик видит состояние до него. */
	observeEvent(event: Event): void {
		const kind = event.kind;
		switch (kind.case) {
			case 'guildCreated': {
				const snapshot = kind.value.snapshot;
				for (const channel of snapshot?.channels ?? []) this.channels.set(channel.channelId, channel);
				this.rememberCounts(snapshot?.guild?.guildId, snapshot?.memberCount ?? 0, snapshot?.onlineCount ?? 0);
				return;
			}
			case 'guildCountsUpdated':
				this.rememberCounts(kind.value.guildId, kind.value.memberCount, kind.value.onlineCount);
				return;
			case 'guildDeleted':
				if (!kind.value.unavailable) this.forgetGuild(kind.value.guildId);
				return;
			case 'channelCreated':
			case 'channelUpdated':
				if (kind.value.channel !== undefined) this.channels.set(kind.value.channel.channelId, kind.value.channel);
				return;
			case 'channelDeleted':
				this.channels.delete(kind.value.channelId);
				return;
			case 'memberAdded':
			case 'userUpdated':
				if (kind.value.user !== undefined) this.rememberUser(kind.value.user);
				return;
			case 'membersChunk': {
				for (const user of kind.value.users) this.rememberUser(user);
				const request = this.requests.get(kind.value.nonce);
				if (request === undefined) return;
				if (kind.value.done) this.requests.delete(kind.value.nonce);
				else this.requests.set(kind.value.nonce, {...request, chunkIndex: request.chunkIndex + 1});
				return;
			}
			case 'messageCreated':
			case 'messageUpdated':
				for (const user of kind.value.users) this.rememberUser(user);
				return;
			case 'directChannelCreated':
				if (kind.value.channel !== undefined) this.directChannels.add(kind.value.channel.channelId);
				if (kind.value.peer !== undefined) this.rememberUser(kind.value.peer);
				return;
			case 'notificationSettingsUpdated':
				if (kind.value.settings !== undefined) this.rememberNotification(kind.value.settings);
				return;
			default:
				return;
		}
	}

	private rememberCounts(guildId: bigint | undefined, memberCount: number, onlineCount: number): void {
		if (guildId !== undefined) this.counts.set(guildId, {memberCount, onlineCount});
	}

	private rememberUser(user: User): void {
		this.users.set(user.userId, user);
	}

	private rememberNotification(row: NotificationSettings): void {
		let rows = this.notifications.get(row.guildId);
		if (rows === undefined) {
			rows = new Map();
			this.notifications.set(row.guildId, rows);
		}
		rows.set(row.channelId, row);
	}

	private forgetGuild(guildId: bigint): void {
		for (const [channelId, channel] of this.channels) {
			if (channel.guildId === guildId) this.channels.delete(channelId);
		}
		this.notifications.delete(guildId);
		this.counts.delete(guildId);
	}
}
