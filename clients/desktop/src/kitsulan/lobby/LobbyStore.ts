// SPDX-License-Identifier: AGPL-3.0-or-later
// Лобби сообществ (Ш5.4в2, Р169): страница и версия по сообществу — из `Synced` (ядро собирает его
// полным из своей модели), снимка вступившему (`GuildCreated`) и события `GuildLobbyUpdated`. Как
// главная, мимо хранилищ Fluxer (Р56). Описание сообщества — тоже здесь: у Fluxer его в модели нет, а
// ненастроенное лобби начинается с него (Р172).

import {create} from '@bufbuild/protobuf';
import type {Event, Synced} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {type Page, PageSchema} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {makeAutoObservable} from 'mobx';

export interface Lobby {
	/** 0 — лобби не настраивали: клиент собирает его сам (Р172). */
	readonly version: bigint;
	readonly page: Page;
}

class LobbyStore {
	/** По id сообщества — строкой, как id у Fluxer. */
	private lobbies = new Map<string, Lobby>();
	private descriptions = new Map<string, string>();

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	get(guildId: string): Lobby | undefined {
		return this.lobbies.get(guildId);
	}

	description(guildId: string): string {
		return this.descriptions.get(guildId) ?? '';
	}

	/** Список сообществ в `Synced` — всегда целиком: чего нет, того у человека больше нет. */
	applySynced(synced: Synced): void {
		this.lobbies = new Map(
			synced.guilds.map((guild) => [
				guild.guildId.toString(),
				{version: guild.lobbyVersion, page: guild.lobby ?? create(PageSchema)},
			]),
		);
		this.descriptions = new Map(
			synced.guilds.map((guild) => [guild.guildId.toString(), guild.structure?.guild?.description ?? '']),
		);
	}

	applyEvent(event: Event): void {
		switch (event.kind.case) {
			case 'guildLobbyUpdated': {
				const {guildId, version, page} = event.kind.value;
				this.put(guildId.toString(), version, page);
				return;
			}
			case 'guildCreated': {
				const snapshot = event.kind.value.snapshot;
				const guildId = snapshot?.guild?.guildId;
				if (snapshot === undefined || guildId === undefined) return;
				this.lobbies.set(guildId.toString(), {
					version: snapshot.lobbyVersion,
					page: snapshot.lobby ?? create(PageSchema),
				});
				this.descriptions.set(guildId.toString(), snapshot.guild?.description ?? '');
				return;
			}
			case 'guildUpdated': {
				const guild = event.kind.value.guild;
				if (guild !== undefined) this.descriptions.set(guild.guildId.toString(), guild.description);
				return;
			}
			case 'guildDeleted':
				if (!event.kind.value.unavailable) {
					this.lobbies.delete(event.kind.value.guildId.toString());
					this.descriptions.delete(event.kind.value.guildId.toString());
				}
				return;
			default:
				return;
		}
	}

	/** Своя правка — сразу, не дожидаясь события; старая версия не откатывает новую. */
	put(guildId: string, version: bigint, page: Page | undefined): void {
		const current = this.lobbies.get(guildId);
		if (current !== undefined && current.version >= version) return;
		this.lobbies.set(guildId, {version, page: page ?? create(PageSchema)});
	}
}

export default new LobbyStore();
