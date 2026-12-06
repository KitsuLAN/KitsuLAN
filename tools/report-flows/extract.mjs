// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Перенос форм жалоб Fluxer в ядро KitsuLAN (паритет 2.4, Р365).
//
// Берёт из исходников Fluxer (`fluxer_api/src/api/report/flows`, `fluxer_api/src/api/content_i18n`)
// экраны, пояснения, начала форм и каталог причин, тексты форм на английском и русском — и пишет их
// данными для ядра:
//
//   services/core/priv/reports/flows.json         экраны, пояснения, начала, причины
//   services/core/priv/reports/copy.en-US.json    тексты `report_flow.*` — английский
//   services/core/priv/reports/copy.ru.json       тексты `report_flow.*` — русский (пустые — нет)
//   services/core/test/fixtures/report_flows.json варианты форм, собранные компилятором Fluxer, —
//                                                 по ним тест сверяет перенос компилятора в ядро
//
// Запуск — Node 23.6+ (типы TypeScript снимаются сами):
//
//   git -C <fluxer> archive <коммит> fluxer_api/src/api/report/flows fluxer_api/src/api/content_i18n \
//     | tar -x -C <каталог>
//   node tools/report-flows/extract.mjs <каталог> <коммит>
//
// Copyright © Fluxer Platform AB и участники Fluxer; данные — под AGPL-3.0-or-later.

import {mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';

const [source, commit] = process.argv.slice(2);
if (!source || !commit) {
	console.error('usage: node tools/report-flows/extract.mjs <каталог исходников Fluxer> <коммит>');
	process.exit(2);
}

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const apiSrc = resolve(source, 'fluxer_api/src');

// Модули Fluxer ссылаются друг на друга через `@app/…` (корень `fluxer_api/src`); типы из
// `@fluxer/…` снимаются вместе с `import type`, значений оттуда компилятору форм не нужно.
registerHooks({
	resolve(specifier, context, next) {
		if (specifier.startsWith('@app/')) {
			return next(pathToFileURL(join(apiSrc, `${specifier.slice('@app/'.length)}.ts`)).href, context);
		}
		return next(specifier, context);
	},
});

const load = (path) => import(pathToFileURL(join(apiSrc, path)).href);
const {REPORT_FLOW_SCREENS, REPORT_FLOW_NOTICES} = await load('api/report/flows/ReportFlowScreens.ts');
const {REPORT_FLOWS} = await load('api/report/flows/ReportFlowDefinitions.ts');
const {REPORT_REASONS} = await load('api/report/flows/ReportReasonCatalog.ts');
const {assertValidReportFlowLibrary, buildReportFlowVariant} = await load('api/report/flows/ReportFlowCompiler.ts');
const {CONTENT_I18N_MESSAGES} = await load('api/content_i18n/ContentI18nMessages.ts');

const library = {flows: REPORT_FLOWS, screens: REPORT_FLOW_SCREENS, notices: REPORT_FLOW_NOTICES};
assertValidReportFlowLibrary(library);

const outcome = (def) => {
	switch (def.type) {
		case 'screen':
			return {type: 'screen', screen_id: def.screenId};
		case 'submit':
			return {type: 'submit', reason: def.reason};
		case 'end':
			return def.noticeId === undefined ? {type: 'end'} : {type: 'end', notice_id: def.noticeId};
		case 'link':
			return {type: 'link', link: def.link};
		default:
			throw new Error(`unknown outcome ${JSON.stringify(def)}`);
	}
};

// Необязательное поле — только если оно есть: у вариантов подзаголовка `null` значит «без
// подзаголовка», а отсутствие — «как обычно».
const put = (target, key, value) => {
	if (value !== undefined) target[key] = value;
	return target;
};

const screens = REPORT_FLOW_SCREENS.map((def) => {
	const screen = {id: def.id, title: def.title};
	put(screen, 'subtitle', def.subtitle);
	if (def.subtitleVariants) {
		screen.subtitle_variants = put(
			put({}, 'dsa', def.subtitleVariants.dsa),
			'self_hosted',
			def.subtitleVariants.selfHosted,
		);
	}
	put(screen, 'urgent', def.urgent);
	if (def.options) {
		screen.options = def.options.map((option) =>
			put({id: option.id, label: option.label, outcome: outcome(option.outcome)}, 'surface', option.surface),
		);
	}
	if (def.checklist) {
		screen.checklist = {
			items: def.checklist.items.map((item) =>
				put(put({id: item.id, label: item.label}, 'description', item.description), 'reason', item.reason),
			),
			min_checked: def.checklist.minChecked,
			outcome: outcome(def.checklist.outcome),
		};
	}
	put(screen, 'next_screen_id', def.nextScreenId);
	return screen;
});

const reasons = Object.entries(REPORT_REASONS).map(([key, def]) => ({
	key,
	label: def.label,
	highest_priority: def.highestPriority,
	message: def.message,
	user: def.user,
	guild: def.guild,
}));

const origin = {
	source: 'Fluxer fluxer_api/src/api/report/flows, fluxer_api/src/api/content_i18n',
	commit,
	copyright: 'Copyright © Fluxer Platform AB и участники Fluxer',
	license: 'AGPL-3.0-or-later',
};

// Тексты: только `report_flow.*`. Шаблоны — ICU MessageFormat Fluxer; ядро подставляет одно
// `{product_name}`, поэтому других полей и экранирования апострофом в текстах быть не должно.
const copy = (messages, where) => {
	const out = {};
	for (const [key, value] of Object.entries(messages)) {
		if (!key.startsWith('report_flow.') || typeof value !== 'string' || value === '') continue;
		const fields = value.match(/\{[^}]*\}/g) ?? [];
		if (fields.some((field) => field !== '{product_name}') || /'[{}'#|]/.test(value)) {
			throw new Error(`${where} ${key}: шаблон сложнее {product_name}: ${value}`);
		}
		out[key] = value;
	}
	return out;
};

const en = copy(CONTENT_I18N_MESSAGES, 'en-US');
const ru = copy(
	JSON.parse(readFileSync(join(apiSrc, 'api/content_i18n/weblate/locales/ru.json'), 'utf8')),
	'ru',
);
for (const key of Object.keys(ru)) {
	if (!Object.hasOwn(en, key)) throw new Error(`ru ${key}: нет в английском`);
}

// Варианты KitsuLAN: только `in_app` (страницы DSA нет, Р358) и всегда свой сервер; ссылка на правила
// есть, если её задал администратор.
const variants = [];
for (const target of Object.keys(REPORT_FLOWS)) {
	for (const guidelinesLinked of [false, true]) {
		const variant = buildReportFlowVariant(library, target, 'in_app', {selfHosted: true, guidelinesLinked});
		variants.push({
			target,
			guidelines_linked: guidelinesLinked,
			revision_hash: variant.revisionHash,
			start_screen_id: variant.startScreenId,
			screens: [...variant.screens.values()].map((screen) => ({
				id: screen.def.id,
				kind: screen.kind,
				subtitle: screen.subtitle,
				options: screen.options.map((option) => option.id),
			})),
			notices: variant.notices.map((notice) => notice.id),
		});
	}
}

const write = (path, data) => {
	const file = join(root, path);
	mkdirSync(dirname(file), {recursive: true});
	writeFileSync(file, `${JSON.stringify(data, null, '\t')}\n`);
	console.log(`${path}`);
};

write('services/core/priv/reports/flows.json', {
	origin,
	flows: Object.fromEntries(Object.entries(REPORT_FLOWS).map(([target, def]) => [target, def.start])),
	notices: REPORT_FLOW_NOTICES.map((notice) => ({id: notice.id, title: notice.title, body: notice.body})),
	screens,
	reasons,
});
write('services/core/priv/reports/copy.en-US.json', {origin, messages: en});
write('services/core/priv/reports/copy.ru.json', {origin, messages: ru});
write('services/core/test/fixtures/report_flows.json', {origin, variants});
console.log(`экранов ${screens.length}, причин ${reasons.length}, текстов en ${Object.keys(en).length}, ru ${Object.keys(ru).length}`);
