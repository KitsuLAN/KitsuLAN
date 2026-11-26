// SPDX-License-Identifier: AGPL-3.0-or-later

import {formatter} from '@lingui/format-po';

export default {
	locales: ['en-US', 'ru'],
	sourceLocale: 'en-US',
	fallbackLocales: {default: 'en-US'},
	catalogs: [
		{
			path: 'src/features/i18n/locales/{locale}/messages',
			include: ['src'],
			exclude: ['**/node_modules/**', '**/*.d.ts'],
		},
	],
	format: formatter({lineNumbers: false}),
	compileNamespace: 'es',
};
