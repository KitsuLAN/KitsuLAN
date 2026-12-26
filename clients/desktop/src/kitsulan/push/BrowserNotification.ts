// SPDX-License-Identifier: AGPL-3.0-or-later
// Заголовок и адрес назначения задаёт клиент. Никаких внешних картинок и ссылок.
export function browserNotification(raw: string | undefined, language: string) {
	if (!raw) return null;
	try {
		const value = JSON.parse(raw);
		if (value?.kitsulan !== 1) return null;
		const ru = language?.toLowerCase().startsWith('ru');
		const generic = ru ? 'Новое сообщение' : 'New message';
		const clean = (s: string) => s.replace(/[\u0000-\u001f\u202a-\u202e\u2066-\u2069]/g, ' ').trim();
		// В закрытом клиенте нет справочника имён. Превью может обрываться внутри упоминания.
		const body = clean(typeof value.body === 'string' ? value.body : '')
			.replace(/<@&\d{1,20}(?:>|$)/g, ru ? '@роль' : '@role')
			.replace(/<@!?\d{1,20}(?:>|$)/g, ru ? '@участник' : '@user')
			.replace(/<#\d{1,20}(?:>|$)/g, ru ? '#канал' : '#channel')
			.replace(/ {2,}/g, ' ');
		const author = (body || value.sender_only === true) && typeof value.author === 'string' ? clean(value.author) : '';
		return {title: 'KitsuLAN', body: author ? author + ' · ' + (value.sender_only === true ? generic : body) : body || generic};
	} catch {
		return null;
	}
}

// On macOS Chrome can finish showNotification before the OS lists the new banner.
// Keep push.waitUntil alive for the visibility check without posting a second banner.
export async function showMessageNotification(
	registration: Pick<ServiceWorkerRegistration, 'showNotification'>,
	message: {title: string; body: string},
	origin: string,
	userAgent: string,
): Promise<void> {
	await registration.showNotification(message.title, {
		body: message.body,
		tag: 'kitsulan-unread',
		data: {url: origin + '/'},
	});
	if (userAgent.includes('Macintosh') && userAgent.includes('Chrome/')) {
		await new Promise<void>((resolve) => setTimeout(resolve, 150));
	}
}
