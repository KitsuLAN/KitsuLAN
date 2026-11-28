// SPDX-License-Identifier: AGPL-3.0-or-later
// Билеты на скачивание вложений сессии (Р199): паспорт на весь неймспейс, окно — час, срок — сутки.
// Хранятся по неймспейсам: один билет открывает все файлы сообщества.

import {attachmentNamespace, kitsunebiFileUrl, namespaceBlobUrl} from './KitsunebiUrl';

export interface AttachmentTicket {
	/** Адрес неймспейса без `/` в конце. */
	readonly blobUrl: string;
	readonly passport: string;
	readonly expiresAtMs: number;
}

export class AttachmentTickets {
	private readonly byNamespace = new Map<string, AttachmentTicket>();

	/**
	 * `node` — адрес узла Kitsunebi инстанса (null — вложений нет). `renewMarginMs` — за сколько до
	 * конца срока билет пора менять: адреса с ним клиент уже продлевает.
	 */
	constructor(
		private readonly node: () => string | null,
		private readonly renewMarginMs: number,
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
			return kitsunebiFileUrl(ticket.blobUrl, hex, channelId, ticket.passport);
		}
		const filesUrl = this.filesUrl();
		if (filesUrl === null) return null;
		return kitsunebiFileUrl(namespaceBlobUrl(filesUrl, attachmentNamespace(guildId, channelId)), hex, channelId, null);
	}
}
