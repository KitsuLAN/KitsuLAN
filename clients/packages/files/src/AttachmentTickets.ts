// SPDX-License-Identifier: AGPL-3.0-or-later
// Билеты на скачивание вложений сессии (Р199): паспорт на весь неймспейс, окно — час, срок — сутки;
// в адресах — ключ узла, обменянный на него (Р366). Хранятся по неймспейсам: один билет открывает все
// файлы сообщества.

import {attachmentNamespace, kitsunebiFileUrl, namespaceBlobUrl} from './KitsunebiUrl';

export interface AttachmentTicket {
	/** Адрес неймспейса без `/` в конце. */
	readonly blobUrl: string;
	/** Пропуск для адресов: ключ узла (`NodeKey.addressPass`) или паспорт ядра. */
	readonly pass: string;
	readonly expiresAtMs: number;
}

/** Билет канала у ядра (`GetAttachmentTicket`), паспорт обменян на ключ; отказ ядра — исключение. */
export type TicketSource = (guildId: bigint, channelId: bigint) => Promise<AttachmentTicket>;

export class AttachmentTickets {
	private readonly byNamespace = new Map<string, AttachmentTicket>();
	private readonly inFlight = new Map<string, Promise<AttachmentTicket | null>>();

	/**
	 * `node` — адрес узла Kitsunebi инстанса (null — вложений нет). `renewMarginMs` — за сколько до
	 * конца срока билет пора менять: адреса с ним клиент уже продлевает. `source` — запрос к ядру.
	 */
	constructor(
		private readonly node: () => string | null,
		private readonly renewMarginMs: number,
		private readonly source: TicketSource,
		private readonly now: () => number = Date.now,
	) {}

	/** Узел Kitsunebi инстанса; null — вложений нет. */
	filesUrl(): string | null {
		return this.node();
	}

	/** Билет, который не пора менять; иначе undefined — взять новый у ядра. */
	current(guildId: bigint, channelId: bigint, nowMs: number): AttachmentTicket | undefined {
		const ticket = this.byNamespace.get(attachmentNamespace(guildId, channelId));
		return ticket !== undefined && ticket.expiresAtMs - this.renewMarginMs > nowMs ? ticket : undefined;
	}

	/** Пора ли спросить ядро: узел есть, а годного билета нет. */
	missing(guildId: bigint, channelId: bigint): boolean {
		return this.node() !== null && this.current(guildId, channelId, this.now()) === undefined;
	}

	/**
	 * Билет канала: годный — сразу, иначе у ядра; запрос на неймспейс один, сколько бы его ни ждали.
	 * Ядро отказало (человек больше не видит канал) или сети нет — null.
	 */
	ensure(guildId: bigint, channelId: bigint): Promise<AttachmentTicket | null> {
		const known = this.current(guildId, channelId, this.now());
		if (known !== undefined) return Promise.resolve(known);
		const namespace = attachmentNamespace(guildId, channelId);
		const pending = this.inFlight.get(namespace);
		if (pending !== undefined) return pending;
		const request = this.source(guildId, channelId).then(
			(ticket) => {
				this.observe(guildId, channelId, ticket);
				return ticket;
			},
			() => null,
		);
		const settled = request.finally(() => this.inFlight.delete(namespace));
		this.inFlight.set(namespace, settled);
		return settled;
	}

	/** Билет из ответа ядра; остаётся тот, что живёт дольше. */
	observe(guildId: bigint, channelId: bigint, ticket: AttachmentTicket): void {
		const namespace = attachmentNamespace(guildId, channelId);
		const known = this.byNamespace.get(namespace);
		if (known === undefined || ticket.expiresAtMs >= known.expiresAtMs) this.byNamespace.set(namespace, ticket);
	}

	/**
	 * Адрес файла канала; нет узла Kitsunebi — null. Без действующего билета — адрес без него: клиент
	 * сочтёт его истёкшим и продлит.
	 */
	fileUrl(guildId: bigint, channelId: bigint, hex: string, nowMs: number): string | null {
		const ticket = this.byNamespace.get(attachmentNamespace(guildId, channelId));
		if (ticket !== undefined && ticket.expiresAtMs > nowMs) {
			return kitsunebiFileUrl(ticket.blobUrl, hex, channelId, ticket.pass);
		}
		const filesUrl = this.filesUrl();
		if (filesUrl === null) return null;
		return kitsunebiFileUrl(namespaceBlobUrl(filesUrl, attachmentNamespace(guildId, channelId)), hex, channelId, null);
	}
}
