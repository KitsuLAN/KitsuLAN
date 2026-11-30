// SPDX-License-Identifier: AGPL-3.0-or-later
// Наследники сообществ (Р288): очередь до трёх участников и срок отсутствия владельца — из структуры
// сообщества ядра (`Guild.heir_ids`, `inherit_after_days`): `Synced`, снимок вступившему, `GuildUpdated`.
// У Fluxer такого нет — своё хранилище, как лобби (Р56). Очередь видят все участники; задаёт владелец,
// наследник может отказаться.

import {homeApi} from '@app/kitsulan/home/HomeStore';
import type {Event, Synced} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {Guild} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {makeAutoObservable} from 'mobx';

export interface Heirs {
	/** По порядку: первый наследует первым. Id — строкой, как у Fluxer. */
	readonly heirIds: ReadonlyArray<string>;
	/** Через сколько дней без входа владельца передать владение; 0 — за отсутствие не передавать. */
	readonly inheritAfterDays: number;
}

/** Сроки, которые принимает ядро. */
export const INHERIT_DAYS: ReadonlyArray<number> = [30, 90, 180, 0];
export const MAX_HEIRS = 3;

const NO_HEIRS: Heirs = {heirIds: [], inheritAfterDays: 90};

const heirsOf = (guild: Guild): Heirs => ({
	heirIds: guild.heirIds.map((id) => id.toString()),
	inheritAfterDays: guild.inheritAfterDays,
});

class GuildHeirs {
	private byGuild = new Map<string, Heirs>();

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	get(guildId: string): Heirs {
		return this.byGuild.get(guildId) ?? NO_HEIRS;
	}

	/** Место человека в очереди с 1; не наследник — 0. */
	position(guildId: string, userId: string | null): number {
		return userId === null ? 0 : this.get(guildId).heirIds.indexOf(userId) + 1;
	}

	/** Сообщества в `Synced` — всегда целиком. */
	applySynced(synced: Synced): void {
		this.byGuild = new Map(
			synced.guilds.flatMap((sync) => {
				const guild = sync.structure?.guild;
				return guild === undefined ? [] : [[sync.guildId.toString(), heirsOf(guild)] as const];
			}),
		);
	}

	applyEvent(event: Event): void {
		switch (event.kind.case) {
			case 'guildCreated': {
				const guild = event.kind.value.snapshot?.guild;
				if (guild !== undefined) this.byGuild.set(guild.guildId.toString(), heirsOf(guild));
				return;
			}
			case 'guildUpdated': {
				const guild = event.kind.value.guild;
				if (guild !== undefined) this.byGuild.set(guild.guildId.toString(), heirsOf(guild));
				return;
			}
			case 'guildDeleted':
				if (!event.kind.value.unavailable) this.byGuild.delete(event.kind.value.guildId.toString());
				return;
			default:
				return;
		}
	}

	/** Владелец: новая очередь и срок. Ядро проверит участие и прочее; новое придёт `GuildUpdated`. */
	async save(guildId: string, heirIds: ReadonlyArray<string>, inheritAfterDays: number): Promise<void> {
		const response = await homeApi().guild.setGuildHeirs({
			guildId: BigInt(guildId),
			heirIds: heirIds.map((id) => BigInt(id)),
			inheritAfterDays,
		});
		if (response.guild !== undefined) this.byGuild.set(guildId, heirsOf(response.guild));
	}

	/** Наследник отказывается. */
	async decline(guildId: string): Promise<void> {
		await homeApi().guild.declineGuildHeir({guildId: BigInt(guildId)});
	}
}

export default new GuildHeirs();
