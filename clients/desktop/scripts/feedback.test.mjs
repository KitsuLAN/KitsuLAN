// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {insertTemplate} from '../src/features/lexical/composer/InsertTemplate.ts';
import {isUnchangedReport, reportTemplate} from '../src/kitsulan/feedback/ReportTemplate.ts';

test('report contains the running build and editable steps, expected and actual results', () => {
	const ru = reportTemplate('624e7bdf', 'ru-RU');
	assert.match(ru, /624e7bdf.*Шаги.*Ожидаемый.*Фактический/s);
	assert.match(reportTemplate(undefined, 'en-US'), /dev.*Steps.*Expected.*Actual/s);
	assert.doesNotMatch(reportTemplate('invalid\n@everyone', 'ru'), /@everyone/);
	assert.ok(isUnchangedReport(ru.replaceAll(' \n', '\r\n'), ru));
	assert.ok(!isUnchangedReport(ru + 'Не загружается файл', ru));
});

test('insert only in an empty editor, even when a draft arrived after rendering', () => {
	const calls = [];
	let wire = '';
	let display = 'черновик';
	const editor = {
		getWireValue: () => wire,
		getDisplayValue: () => display,
		insertTextAtCursor: (text) => { wire = text; calls.push(text); },
		focus: () => calls.push('focus'),
	};
	insertTemplate(null, 'post');
	insertTemplate(editor, 'post');
	display = '';
	wire = '<@123>';
	insertTemplate(editor, 'post');
	assert.deepEqual(calls, []);
	wire = '';
	insertTemplate(editor, 'post');
	insertTemplate(editor, 'post');
	assert.deepEqual(calls, ['post', 'focus']);
});
