// SPDX-License-Identifier: AGPL-3.0-or-later
// Состав сообществ: версия сообщества растёт, когда кто-то вступил или вышел, и после `Synced`
// (вступления за время без связи). Сигнал тем, кто показывает участников ответом запроса, а не списком
// шлюза, — странице «Участники»: та повторяет поиск.

import type {Event} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {makeAutoObservable} from 'mobx';

class MemberRoster {
	private byGuild = new Map<string, number>();
	private synced = 0;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	/** Версия состава сообщества — только для сравнения с прежней. */
	version(guildId: string): number {
		return this.synced + (this.byGuild.get(guildId) ?? 0);
	}

	applySynced(): void {
		this.synced += 1;
	}

	applyEvent(event: Event): void {
		switch (event.kind.case) {
			case 'memberAdded': {
				const guildId = event.kind.value.member?.guildId;
				if (guildId !== undefined) this.changed(guildId.toString());
				return;
			}
			case 'memberRemoved':
				this.changed(event.kind.value.guildId.toString());
				return;
			default:
				return;
		}
	}

	private changed(guildId: string): void {
		this.byGuild.set(guildId, (this.byGuild.get(guildId) ?? 0) + 1);
	}
}

export default new MemberRoster();
