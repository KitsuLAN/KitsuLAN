// SPDX-License-Identifier: AGPL-3.0-or-later
// Строки оболочки. Каталоги Lingui грузит Fluxer в каждом окне, у каждого аккаунта — свой язык;
// оболочке хватает нескольких строк по языку браузера, чтобы не тянуть в неё Lingui.

const TEXT = {
	ru: {
		addInstance: 'Добавить инстанс',
		signIn: 'Вход в инстанс',
		remove: 'Убрать из колонки',
		mentions: (count: number) => `Упоминаний: ${count}`,
		instanceAddress: 'Адрес инстанса',
		add: 'Добавить',
		badAddress: 'Это не похоже на адрес инстанса',
		collapse: 'Свернуть колонку',
		expand: 'Показать колонку инстансов',
		asList: 'Показывать списком под домиком',
		tabs: 'Вкладки',
		newTab: 'Новая вкладка — главная инстанса',
		closeTab: 'Закрыть вкладку',
		loading: 'Загрузка…',
		openBeside: 'Открыть рядом',
		closePane: 'Закрыть панель',
		dropLeft: 'Открыть слева',
		dropRight: 'Открыть справа',
		detach: 'В отдельное окно',
		attach: 'Вернуть из окна',
		detached: 'В отдельном окне',
	},
	en: {
		addInstance: 'Add an instance',
		signIn: 'Sign in to an instance',
		remove: 'Remove from the column',
		mentions: (count: number) => `Mentions: ${count}`,
		instanceAddress: 'Instance address',
		add: 'Add',
		badAddress: "That doesn't look like an instance address",
		collapse: 'Collapse the column',
		expand: 'Show the instance column',
		asList: 'Show as a list under the home button',
		tabs: 'Tabs',
		newTab: 'New tab — instance home',
		closeTab: 'Close tab',
		loading: 'Loading…',
		openBeside: 'Open beside',
		closePane: 'Close pane',
		dropLeft: 'Open on the left',
		dropRight: 'Open on the right',
		detach: 'Open in a separate window',
		attach: 'Bring back from the window',
		detached: 'In a separate window',
	},
} as const;

export const shellText = navigator.language.toLowerCase().startsWith('ru') ? TEXT.ru : TEXT.en;
