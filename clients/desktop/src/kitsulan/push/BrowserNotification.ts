// SPDX-License-Identifier: AGPL-3.0-or-later
// Заголовок и адрес назначения задаёт клиент. Никаких внешних картинок и ссылок.
export function browserNotification(raw: string | undefined, language: string) {
	if (!raw) return null;
	try {
		const value = JSON.parse(raw);
		if (value?.kitsulan !== 1) return null;
		const generic = language?.toLowerCase().startsWith('ru') ? 'Новое сообщение' : 'New message';
		const clean = (s: string) => s.replace(/[\u0000-\u001f\u202a-\u202e\u2066-\u2069]/g, ' ').trim();
		const body = typeof value.body === 'string' ? clean(value.body) : '';
		const author = body && typeof value.author === 'string' ? clean(value.author) : '';
		return {title: 'KitsuLAN', body: body ? (author ? author + ' · ' + body : body) : generic};
	} catch {
		return null;
	}
}
