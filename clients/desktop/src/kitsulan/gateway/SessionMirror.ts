// SPDX-License-Identifier: AGPL-3.0-or-later

import type {GuildCounts, TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {replaceEncryptedChannels} from '@app/kitsulan/voice/e2ee/EncryptedChannels';
import type {AttachmentTickets} from '@kitsulan/files/src/AttachmentTickets';
import type {DirectChannel, DirectGroup} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import type {Event, Synced} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {Channel, Guild, Member} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {FriendshipState} from '@kitsulan/proto/kitsulan/relationship/v1/relationship_pb';
import type {NotificationSettings, UserSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import type {Thread} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';
import {observable, runInAction} from 'mobx';

const NONCE_MAP_LIMIT = 1024;

interface MemberRequestGroup {
	readonly nonce: string | undefined;
	chunks: number;
	open: number;
}

/** Случайный ненулевой fixed64. */
function randomNonce(): bigint {
	const [value] = crypto.getRandomValues(new BigUint64Array(1));
	return value === 0n ? 1n : value;
}

/** Пары nonce в обе стороны; сверх предела забываются самые старые. */
class NonceMap {
	private readonly byFluxer = new Map<string, bigint>();
	private readonly byOurs = new Map<bigint, string>();

	constructor(private readonly limit: number) {}

	ours(fluxer: string): bigint | undefined {
		return this.byFluxer.get(fluxer);
	}

	fluxer(ours: bigint): string | undefined {
		return this.byOurs.get(ours);
	}

	add(fluxer: string, ours: bigint): bigint {
		this.byFluxer.set(fluxer, ours);
		this.byOurs.set(ours, fluxer);
		while (this.byFluxer.size > this.limit) {
			const [oldest, oldestOurs] = this.byFluxer.entries().next().value as [string, bigint];
			this.byFluxer.delete(oldest);
			this.byOurs.delete(oldestOurs);
		}
		return ours;
	}
}

/**
 * Память сессии для переводчика: события ядра частичные (участник без карточки, одна строка
 * настроек, канал без прав категории), а Fluxer ждёт целое. Здесь — только то, что нужно для
 * перевода; хранилища Fluxer по-прежнему его забота.
 */
export class SessionMirror {
	private selfId = 0n;
	private readonly friends = new Set<bigint>();
	private readonly users = new Map<bigint, User>();
	private readonly guilds = new Map<bigint, Guild>();
	/** Участники, которых сессия видела: гильдия → пользователь → участие. */
	private readonly members = new Map<bigint, Map<bigint, Member>>();
	private readonly channels = new Map<bigint, Channel>();
	/** Ветки (Р360), которые сессия видела: их сообщество — для команд сообщений в ветке. */
	private readonly threads = new Map<bigint, Thread>();
	/** Личные каналы сессии — с `can_send`: им мост отвечает, можно ли звонить (Р285). */
	private readonly directGroups = new Map<bigint, DirectGroup>();
	private readonly directChannels = observable.map<bigint, DirectChannel>(undefined, {deep: false});
	private readonly notifications = new Map<bigint, Map<bigint, NotificationSettings>>();
	/** Свой nonce запроса участников → общий учёт запроса Fluxer (по id он делится на части). */
	private readonly requests = new Map<bigint, MemberRequestGroup>();
	/**
	 * Nonce сообщений: Fluxer → ядро и обратно. Живёт со шлюзом, а не с сессией: повтор отправки
	 * после переподключения должен попасть в тот же nonce.
	 */
	private readonly nonces = new NonceMap(NONCE_MAP_LIMIT);
	private readonly counts = new Map<bigint, GuildCounts>();
	/** Настройки аккаунта: для моста — ответ на запрос настроек и версия блока настроек клиента. */
	private settings: UserSettings | undefined;
	private nextNonce = 1n;

	/** `tickets` — билеты на вложения учётной записи: их берёт мост, адреса строит переводчик. */
	constructor(private readonly tickets: AttachmentTickets) {}

	context(nowMs: number, deviceLocale: string): TranslateContext {
		return {
			selfId: this.selfId,
			isFriend: (userId) => this.friends.has(userId),
			nowMs,
			deviceLocale,
			user: (userId) => this.users.get(userId),
			guild: (guildId) => this.guilds.get(guildId),
			member: (guildId, userId) => this.members.get(guildId)?.get(userId),
			channel: (channelId) => this.channels.get(channelId),
			thread: (threadId) => this.threads.get(threadId),
			children: (categoryId) => [...this.channels.values()].filter((channel) => channel.parentId === categoryId),
			notifications: (guildId) => [...(this.notifications.get(guildId)?.values() ?? [])],
			memberRequest: (nonce) => {
				const group = this.requests.get(nonce);
				return group && {nonce: group.nonce, chunkIndex: group.chunks, openParts: group.open};
			},
			fluxerNonce: (nonce) => this.nonces.fluxer(nonce),
			guildCounts: (guildId) => this.counts.get(guildId),
			attachmentUrl: (guildId, channelId, hex) => this.tickets.fileUrl(guildId, channelId, hex, nowMs),
			directGroup: (channelId) => this.directGroups.get(channelId),
			directChannel: (channelId) => this.directChannels.get(channelId),
		};
	}

	/** Гильдия канала: 0n — личный канал; undefined — сессия такого канала не знает. */
	guildOf(channelId: bigint): bigint | undefined {
		if (this.directChannels.has(channelId) || this.directGroups.has(channelId)) return 0n;
		return this.channels.get(channelId)?.guildId ?? this.threads.get(channelId)?.guildId;
	}

	/** Ветка из ответа команды (создание, запрос, списки) — без порядка с событиями: она только новее. */
	observeThread(thread: Thread): void {
		this.threads.set(thread.threadId, thread);
	}

	/** Личный канал, открытый командой этой сессии. */
	observeDirectChannel(channel: DirectChannel, peer: User | undefined): void {
		runInAction(() => this.directChannels.set(channel.channelId, channel));
		if (peer !== undefined) this.rememberUser(peer);
	}

	/** Люди из ответа команды (история, догонка): события о них потом придут без карточки. */
	observeUsers(users: ReadonlyArray<User>): void {
		for (const user of users) this.rememberUser(user);
	}

	/**
	 * Запрос участников Fluxer из `parts` запросов ядру: у каждого свой nonce, ответ Fluxer — один
	 * поток кусков с его nonce.
	 */
	openMemberRequest(nonce: string | undefined, parts = 1): Array<bigint> {
		const group: MemberRequestGroup = {nonce, chunks: 0, open: parts};
		const own: Array<bigint> = [];
		for (let i = 0; i < parts; i++) {
			own.push(this.nextNonce);
			this.requests.set(this.nextNonce, group);
			this.nextNonce += 1n;
		}
		return own;
	}

	/**
	 * Строка уведомлений из ответа команды. Порядка с событиями у ответа нет: берётся, только если не
	 * старше известной (время строки у ядра только растёт).
	 */
	observeNotification(row: NotificationSettings): void {
		const known = this.notifications.get(row.guildId)?.get(row.channelId);
		if (known === undefined || row.updatedAtMs >= known.updatedAtMs) this.rememberNotification(row);
	}

	userSettings(): UserSettings | undefined {
		return this.settings;
	}

	/**
	 * Настройки из ответа команды или ошибки. Порядка с событиями у ответа нет, поэтому они берутся,
	 * только если блок настроек клиента в них новее: тогда новее и всё остальное — сервер отдал
	 * состояние после записи, о которой событие ещё не пришло.
	 */
	observeUserSettings(settings: UserSettings): void {
		if (this.settings === undefined || settings.clientPreferencesVersion > this.settings.clientPreferencesVersion) {
			this.settings = settings;
		}
	}

	/** Nonce ядра для отправки: тот же для того же nonce Fluxer (повтор), новый случайный — иначе. */
	outgoingNonce(fluxerNonce: string | undefined): bigint {
		if (fluxerNonce === undefined || fluxerNonce.length === 0) return randomNonce();
		return this.nonces.ours(fluxerNonce) ?? this.nonces.add(fluxerNonce, randomNonce());
	}

	clear(): void {
		this.selfId = 0n;
		this.users.clear();
		this.friends.clear();
		this.guilds.clear();
		this.members.clear();
		this.channels.clear();
		this.threads.clear();
		runInAction(() => this.directChannels.clear());
		this.directGroups.clear();
		this.notifications.clear();
		this.requests.clear();
		this.counts.clear();
		this.settings = undefined;
	}

	/** Новая сессия (`Synced`): прошлое забыто, как и в хранилищах Fluxer после READY. */
	observeSynced(synced: Synced): void {
		this.clear();
		if (synced.user !== undefined) {
			this.selfId = synced.user.userId;
			this.rememberUser(synced.user);
		}
		for (const f of synced.friendships) {
			if (f.state === FriendshipState.FRIEND) this.friends.add(f.userId);
		}
		for (const user of synced.users) this.rememberUser(user);
		for (const sync of synced.guilds) {
			this.rememberCounts(sync.guildId, sync.memberCount, sync.onlineCount);
			if (sync.selfMember !== undefined) this.rememberMember(sync.selfMember);
			for (const thread of sync.threads) this.threads.set(thread.threadId, thread);
			const structure = sync.structure;
			if (structure === undefined) continue;
			for (const channel of structure.channels) this.channels.set(channel.channelId, channel);
			if (structure.guild !== undefined) this.guilds.set(structure.guild.guildId, structure.guild);
		}
		if (synced.visit?.guild !== undefined) {
			this.guilds.set(synced.visit.guild.guildId, synced.visit.guild);
			for (const channel of synced.visit.channels) this.channels.set(channel.channelId, channel);
		}
		for (const group of synced.directGroups) {
			this.directGroups.set(group.channelId, group);
			for (const member of group.members) if (member.userId !== this.selfId) this.rememberUser(member);
		}
		runInAction(() => {
			for (const channel of synced.directChannels) this.directChannels.set(channel.channelId, channel);
		});
		for (const row of synced.notificationSettings) this.rememberNotification(row);
		this.settings = synced.userSettings;
		this.publishEncrypted();
	}

	/** Флаги шифрования звонков голосовых каналов — интерфейсу (Ш7д). */
	private publishEncrypted(): void {
		replaceEncryptedChannels(
			[...this.channels.values()].filter((channel) => channel.e2ee).map((channel) => channel.channelId.toString()),
		);
	}

	/** Запомнить, что принесло событие, — после перевода: переводчик видит состояние до него. */
	observeEvent(event: Event): void {
		this.rememberEvent(event);
		switch (event.kind.case) {
			case 'guildCreated':
			case 'guildDeleted':
			case 'channelCreated':
			case 'channelUpdated':
			case 'channelDeleted':
				this.publishEncrypted();
		}
	}

	private rememberEvent(event: Event): void {
		const kind = event.kind;
		switch (kind.case) {
			case 'guildCreated': {
				const snapshot = kind.value.snapshot;
				if (snapshot?.guild && this.guilds.get(snapshot.guild.guildId)?.visiting) {
					this.forgetGuild(snapshot.guild.guildId);
				}
				for (const channel of snapshot?.channels ?? []) this.channels.set(channel.channelId, channel);
				for (const thread of snapshot?.threads ?? []) this.threads.set(thread.threadId, thread);
				this.rememberCounts(snapshot?.guild?.guildId, snapshot?.memberCount ?? 0, snapshot?.onlineCount ?? 0);
				if (snapshot?.selfMember !== undefined) this.rememberMember(snapshot.selfMember);
				if (snapshot?.guild !== undefined) this.guilds.set(snapshot.guild.guildId, snapshot.guild);
				return;
			}
			case 'guildUpdated':
				if (kind.value.guild !== undefined) this.guilds.set(kind.value.guild.guildId, kind.value.guild);
				return;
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
				for (const [threadId, thread] of this.threads) {
					if (thread.parentId === kind.value.channelId) this.threads.delete(threadId);
				}
				return;
			// Ветки (Р360).
			case 'threadCreated':
			case 'threadUpdated':
				if (kind.value.thread !== undefined) this.threads.set(kind.value.thread.threadId, kind.value.thread);
				return;
			case 'threadDeleted':
				this.threads.delete(kind.value.threadId);
				return;
			case 'threadListSync':
				for (const thread of kind.value.threads) this.threads.set(thread.threadId, thread);
				return;
			case 'threadMembersUpdated':
				for (const entry of kind.value.added) {
					if (entry.member !== undefined) this.rememberMember(entry.member);
					if (entry.user !== undefined) this.rememberUser(entry.user);
				}
				return;
			case 'threadMemberList':
				for (const entry of kind.value.members) {
					if (entry.member !== undefined) this.rememberMember(entry.member);
					if (entry.user !== undefined) this.rememberUser(entry.user);
				}
				return;
			case 'memberAdded':
				if (kind.value.user !== undefined) this.rememberUser(kind.value.user);
				if (kind.value.member !== undefined) this.rememberMember(kind.value.member);
				return;
			case 'blockUpdated':
				if (kind.value.blocked) this.friends.delete(kind.value.userId);
				return;
			case 'friendshipUpdated':
				if (kind.value.state === FriendshipState.FRIEND) this.friends.add(kind.value.userId);
				else this.friends.delete(kind.value.userId);
				if (kind.value.user !== undefined) this.rememberUser(kind.value.user);
				return;
			case 'userUpdated':
				if (kind.value.user !== undefined) this.rememberUser(kind.value.user);
				return;
			case 'memberUpdated':
				if (kind.value.member !== undefined) this.rememberMember(kind.value.member);
				return;
			case 'memberRemoved':
				this.members.get(kind.value.guildId)?.delete(kind.value.userId);
				return;
			case 'membersChunk': {
				for (const user of kind.value.users) this.rememberUser(user);
				for (const member of kind.value.members) this.rememberMember(member);
				const group = this.requests.get(kind.value.nonce);
				if (group === undefined) return;
				group.chunks += 1;
				if (kind.value.done) {
					group.open -= 1;
					this.requests.delete(kind.value.nonce);
				}
				return;
			}
			case 'memberListUpdate':
				for (const sync of kind.value.syncs) {
					for (const row of sync.rows) {
						if (row.kind.case !== 'member') continue;
						if (row.kind.value.user !== undefined) this.rememberUser(row.kind.value.user);
						if (row.kind.value.member !== undefined) this.rememberMember(row.kind.value.member);
					}
				}
				return;
			case 'messageCreated':
			case 'messageUpdated':
				for (const user of kind.value.users) this.rememberUser(user);
				for (const member of kind.value.members) this.rememberMember(member);
				return;
			case 'directGroupChanged': {
				const {channelId, group} = kind.value;
				if (group === undefined) this.directGroups.delete(channelId);
				else {
					this.directGroups.set(channelId, group);
					for (const member of group.members) if (member.userId !== this.selfId) this.rememberUser(member);
				}
				break;
			}
			case 'directChannelClosed':
				runInAction(() => this.directChannels.delete(kind.value.channelId));
				return;
			case 'directChannelCreated':
				if (kind.value.channel !== undefined) this.observeDirectChannel(kind.value.channel, undefined);
				if (kind.value.peer !== undefined) this.rememberUser(kind.value.peer);
				return;
			case 'directChannelUpdated':
				if (kind.value.channel !== undefined) this.observeDirectChannel(kind.value.channel, undefined);
				return;
			case 'notificationSettingsUpdated':
				if (kind.value.settings !== undefined) this.rememberNotification(kind.value.settings);
				return;
			case 'userSettingsUpdated':
				if (kind.value.settings !== undefined) this.settings = kind.value.settings;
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

	private rememberMember(member: Member): void {
		let members = this.members.get(member.guildId);
		if (members === undefined) {
			members = new Map();
			this.members.set(member.guildId, members);
		}
		members.set(member.userId, member);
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
		for (const [threadId, thread] of this.threads) {
			if (thread.guildId === guildId) this.threads.delete(threadId);
		}
		this.notifications.delete(guildId);
		this.counts.delete(guildId);
		this.members.delete(guildId);
		this.guilds.delete(guildId);
	}
}
