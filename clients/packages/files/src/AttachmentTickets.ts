// SPDX-License-Identifier: AGPL-3.0-or-later
// Для сообществ и групповых ЛС билет ограничен файлом, для парных ЛС — диалогом.

import {attachmentNamespace, kitsunebiFileUrl, namespaceBlobUrl} from './KitsunebiUrl';

export interface AttachmentTicket {
	/** Адрес неймспейса без `/` в конце. */
	readonly blobUrl: string;
	/** Пропуск для адресов: ключ узла (`NodeKey.addressPass`) или паспорт ядра. */
	readonly pass: string;
	readonly expiresAtMs: number;
}

export type TicketSource = (guildId: bigint, channelId: bigint, hex: string, messageId: bigint) => Promise<AttachmentTicket>;

export class AttachmentTickets {
	private readonly byFile = new Map<string, AttachmentTicket>();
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
		private readonly isGroup: (channel: bigint) => boolean = () => false,
	) {}

	private ticketKey(guildId: bigint, channelId: bigint, hex: string): string {
		return guildId === 0n && !this.isGroup(channelId)
			? attachmentNamespace(guildId, channelId)
			: [guildId, channelId, hex].join(':');
	}

	/** Узел Kitsunebi инстанса; null — вложений нет. */
	filesUrl(): string | null {
		return this.node();
	}

	/** Билет, который не пора менять; иначе undefined — взять новый у ядра. */
	current(guildId: bigint, channelId: bigint, nowMs: number, hex = ''): AttachmentTicket | undefined {
		const ticket = this.byFile.get(this.ticketKey(guildId, channelId, hex));
		return ticket !== undefined && ticket.expiresAtMs - this.renewMarginMs > nowMs ? ticket : undefined;
	}

	/** Пора ли спросить ядро: узел есть, а годного билета нет. */
	missing(guildId: bigint, channelId: bigint, hex: string): boolean {
		return this.node() !== null && this.current(guildId, channelId, this.now(), hex) === undefined;
	}

	/**
	 * Билет канала: годный — сразу, иначе у ядра; запрос на файл один, сколько бы его ни ждали.
	 * Ядро отказало (человек больше не видит канал) или сети нет — null.
	 */
	ensure(guildId: bigint, channelId: bigint, hex: string, messageId = 0n): Promise<AttachmentTicket | null> {
		const known = this.current(guildId, channelId, this.now(), hex);
		if (known !== undefined) return Promise.resolve(known);
		const key = this.ticketKey(guildId, channelId, hex);
		const pending = this.inFlight.get(key);
		if (pending !== undefined) return pending;
		const request = this.source(guildId, channelId, hex, messageId).then(
			(ticket) => {
				this.observe(guildId, channelId, ticket, hex);
				return ticket;
			},
			() => null,
		);
		const settled = request.finally(() => this.inFlight.delete(key));
		this.inFlight.set(key, settled);
		return settled;
	}

	/** Билет из ответа ядра; остаётся тот, что живёт дольше. */
	observe(guildId: bigint, channelId: bigint, ticket: AttachmentTicket, hex = ''): void {
		const key = this.ticketKey(guildId, channelId, hex);
		const known = this.byFile.get(key);
		if (known !== undefined && ticket.expiresAtMs < known.expiresAtMs) return;
		this.byFile.delete(key);
		this.byFile.set(key, ticket);
		// Ограничиваем число сохранённых ключей при долгой прокрутке.
		if (this.byFile.size > 2048) {
			const oldest = this.byFile.keys().next();
			if (!oldest.done) this.byFile.delete(oldest.value);
		}
	}

	/**
	 * Адрес файла канала; нет узла Kitsunebi — null. Без действующего билета — адрес без него: клиент
	 * сочтёт его истёкшим и продлит.
	 */
	fileUrl(guildId: bigint, channelId: bigint, hex: string, nowMs: number): string | null {
		const ticket = this.byFile.get(this.ticketKey(guildId, channelId, hex));
		if (ticket !== undefined && ticket.expiresAtMs > nowMs) {
			return kitsunebiFileUrl(ticket.blobUrl, hex, channelId, ticket.pass);
		}
		const filesUrl = this.filesUrl();
		if (filesUrl === null) return null;
		return kitsunebiFileUrl(namespaceBlobUrl(filesUrl, attachmentNamespace(guildId, channelId)), hex, channelId, null);
	}
}
