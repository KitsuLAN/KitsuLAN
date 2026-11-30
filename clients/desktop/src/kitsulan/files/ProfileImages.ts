// SPDX-License-Identifier: AGPL-3.0-or-later
// Аватары и баннеры (30.11, Р22): картинки лежат в Kitsunebi, неймспейс `kitsulan:instance`, а не на
// медиа-сервере Fluxer. Читать их может любой человек инстанса — по билету ядра на весь неймспейс
// (`GetProfileImagesTicket`). Билет один на окно аккаунта: окно — один инстанс. Он приходит в `Synced`
// — раньше, чем Fluxer рисует людей: компоненты Fluxer считают адрес аватара один раз и билет, пришедший
// позже, не заметили бы. Для долгой сессии он обновляется запросом до конца срока. Адрес картинки
// собирает `AvatarUtils` Fluxer через `url`; без билета адреса нет — заглушка.

import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {ProfileImagesTicket} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {makeAutoObservable, runInAction} from 'mobx';

/** Обновить билет заранее: за 10 минут до конца срока. */
const REFRESH_BEFORE_MS = 10 * 60_000;
const RETRY_MS = 60_000;

interface Ticket {
	readonly blobUrl: string;
	readonly passport: string;
	readonly expiresAtMs: number;
}

class ProfileImages {
	ticket: Ticket | null = null;
	private api: KitsulanApi | null = null;
	private timer: ReturnType<typeof setTimeout> | null = null;

	constructor() {
		makeAutoObservable<ProfileImages, 'api' | 'timer'>(this, {api: false, timer: false}, {autoBind: true});
	}

	/** `Synced`: билет ядра — сразу, до `READY`; дальше держать его свежим запросами через `api`. */
	start(api: KitsulanApi, ticket: ProfileImagesTicket | undefined): void {
		this.api = api;
		if (ticket !== undefined) this.apply(ticket);
		if (this.ticket === null || this.ticket.expiresAtMs - Date.now() < REFRESH_BEFORE_MS) void this.refresh();
		else this.schedule(this.ticket.expiresAtMs - Date.now() - REFRESH_BEFORE_MS);
	}

	/**
	 * Адрес картинки профиля: `hash` — hex BLAKE3 (так Fluxer хранит `avatar` и `banner`), `size` — подсказка
	 * Kitsunebi: уменьшенная копия до 800 px, если её хватает. Нет билета — `null`.
	 */
	url(hash: string, size?: number): string | null {
		const ticket = this.ticket;
		if (ticket === null || !/^[0-9a-f]{64}$/.test(hash)) return null;
		const params = new URLSearchParams({passport: ticket.passport});
		if (size) {
			params.set('width', String(size));
			params.set('height', String(size));
		}
		return `${ticket.blobUrl}/${hash}?${params}`;
	}

	private async refresh(): Promise<void> {
		const api = this.api;
		if (api === null) return;
		try {
			const {ticket} = await api.identity.getProfileImagesTicket({});
			if (ticket === undefined) throw new Error('ядро не прислало билет');
			runInAction(() => this.apply(ticket));
			this.schedule(Math.max(Number(ticket.expiresAtMs) - Date.now() - REFRESH_BEFORE_MS, RETRY_MS));
		} catch {
			// Нет связи или вложений на инстансе: картинки — заглушки, попробуем ещё.
			this.schedule(RETRY_MS);
		}
	}

	private apply(ticket: ProfileImagesTicket): void {
		this.ticket = {blobUrl: ticket.blobUrl, passport: ticket.passport, expiresAtMs: Number(ticket.expiresAtMs)};
	}

	private schedule(delayMs: number): void {
		if (this.timer !== null) clearTimeout(this.timer);
		this.timer = setTimeout(() => void this.refresh(), delayMs);
	}
}

export default new ProfileImages();
