// SPDX-License-Identifier: AGPL-3.0-or-later
export function categories(t: (ru: string, en: string) => string) {
	return new Map([
		['gaming', t('Игры', 'Gaming')],
		['music', t('Музыка', 'Music')],
		['entertainment', t('Развлечения', 'Entertainment')],
		['education', t('Образование', 'Education')],
		['technology', t('Наука и технологии', 'Science & technology')],
		['creators', t('Авторы', 'Creators')],
		['anime', t('Аниме и манга', 'Anime & manga')],
		['movies', t('Кино и сериалы', 'Movies & TV')],
		['other', t('Другое', 'Other')],
	]);
}
