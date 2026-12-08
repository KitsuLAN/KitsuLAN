// SPDX-License-Identifier: AGPL-3.0-or-later
// Аватары и баннеры (30.11, Р22): картинки лежат в Kitsunebi, неймспейс `kitsulan:instance`, а не на
// медиа-сервере Fluxer. Читать их может любой человек инстанса — по билету ядра на весь неймспейс
// (`GetProfileImagesTicket`). Билет один на окно аккаунта: окно — один инстанс. Он приходит в `Synced`
// — раньше, чем Fluxer рисует людей: компоненты Fluxer считают адрес аватара один раз и билет, пришедший
// позже, не заметили бы. Для долгой сессии он обновляется запросом до конца срока. Адрес картинки
// собирает `AvatarUtils` Fluxer через `url`; без билета адреса нет — заглушка. До входа (страница приглашения)
// билета нет: значок и заставку сообщества ядро отдаёт в `GetInvite` адресами с паспортом на один файл
// (Р289) — `rememberPublic`. Паспорт билета клиент меняет у узла на короткий ключ (Р366): билет `Synced`
// — с паспортом до ответа узла (узел принимает и его), продлённый — уже с ключом.

import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {passParam} from '@kitsulan/files/src/KitsunebiUrl';
import {addressPass, exchangeNodeKey} from '@kitsulan/files/src/NodeKey';
import type {PublicImage} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import type {ProfileImagesTicket} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {makeAutoObservable, runInAction} from 'mobx';

/** Обновить билет заранее: за 10 минут до конца срока. */
const REFRESH_BEFORE_MS = 10 * 60_000;
const RETRY_MS = 60_000;

interface Ticket {
	readonly blobUrl: string;
	/** Паспорт ядра: его меняют на ключ, по нему сверяют билет. */
	readonly passport: string;
	/** Для адресов: ключ узла, пока его нет — паспорт. */
	readonly pass: string;
	readonly expiresAtMs: number;
}

const hexOf = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');

class ProfileImages {
	ticket: Ticket | null = null;
	/** Картинки для гостя: hex BLAKE3 → адрес с паспортом на этот файл и до какого времени он годен. */
	publicImages = new Map<string, {readonly url: string; readonly expiresAtMs: number}>();
	private api: KitsulanApi | null = null;
	private timer: ReturnType<typeof setTimeout> | null = null;

	constructor() {
		makeAutoObservable<ProfileImages, 'api' | 'timer'>(this, {api: false, timer: false}, {autoBind: true});
	}

	/** `Synced`: билет ядра — сразу, до `READY`; дальше держать его свежим запросами через `api`. */
	start(api: KitsulanApi, ticket: ProfileImagesTicket | undefined): void {
		this.api = api;
		if (ticket !== undefined) this.receive(ticket);
		if (this.ticket === null || this.ticket.expiresAtMs - Date.now() < REFRESH_BEFORE_MS) void this.refresh();
		else this.schedule(this.ticket.expiresAtMs - Date.now() - REFRESH_BEFORE_MS);
	}

	/**
	 * Адрес картинки профиля: `hash` — hex BLAKE3 (так Fluxer хранит `avatar` и `banner`), `size` — подсказка
	 * Kitsunebi: уменьшенная копия до 800 px, если её хватает. Нет билета — `null`.
	 */
	url(hash: string, size?: number): string | null {
		const ticket = this.ticket;
		if (!/^[0-9a-f]{64}$/.test(hash)) return null;
		if (ticket === null) return this.publicUrl(hash);
		const params = new URLSearchParams({[passParam(ticket.pass)]: ticket.pass});
		if (size) {
			params.set('width', String(size));
			params.set('height', String(size));
		}
		// Экономия трафика (Р367): GIF-аватар — неподвижный первый кадр той же ступени (Р292); у
		// неподвижной картинки параметр ни на что не влияет.
		if (PassiveMode.on) params.set('still', '1');
		return `${ticket.blobUrl}/${hash}?${params}`;
	}

	/** `GetInvite`: картинки сообщества для страницы приглашения до входа. */
	rememberPublic(images: ReadonlyArray<PublicImage>): void {
		for (const image of images) {
			this.publicImages.set(hexOf(image.blake3), {url: image.url, expiresAtMs: Number(image.expiresAtMs)});
		}
	}

	private publicUrl(hash: string): string | null {
		const image = this.publicImages.get(hash);
		return image !== undefined && image.expiresAtMs > Date.now() ? image.url : null;
	}

	private async refresh(): Promise<void> {
		const api = this.api;
		if (api === null) return;
		try {
			const {ticket} = await api.identity.getProfileImagesTicket({});
			if (ticket === undefined) throw new Error('ядро не прислало билет');
			const pass = await addressPass(ticket.blobUrl, ticket.passport);
			runInAction(() => this.apply(ticket, pass));
			this.schedule(Math.max(Number(ticket.expiresAtMs) - Date.now() - REFRESH_BEFORE_MS, RETRY_MS));
		} catch {
			// Нет связи или вложений на инстансе: картинки — заглушки, попробуем ещё.
			this.schedule(RETRY_MS);
		}
	}

	/**
	 * Билет `Synced` — без ожидания узла: адреса с паспортом, ключ — когда узел ответит. Тот же паспорт
	 * (переподключение в том же окне) — билет и его ключ остаются: адреса картинок не меняются.
	 */
	private receive(ticket: ProfileImagesTicket): void {
		if (this.ticket?.passport === ticket.passport) return;
		const received = this.apply(ticket, ticket.passport);
		void exchangeNodeKey(received.blobUrl, received.passport).then((key) => {
			// Пока узел отвечал, мог прийти билет новее: ключ — только к своему паспорту.
			if (key !== null && this.ticket === received) this.apply(ticket, key.key);
		});
	}

	private apply(ticket: ProfileImagesTicket, pass: string): Ticket {
		this.ticket = {
			blobUrl: ticket.blobUrl,
			passport: ticket.passport,
			pass,
			expiresAtMs: Number(ticket.expiresAtMs),
		};
		return this.ticket;
	}

	private schedule(delayMs: number): void {
		if (this.timer !== null) clearTimeout(this.timer);
		this.timer = setTimeout(() => void this.refresh(), delayMs);
	}
}

export default new ProfileImages();
