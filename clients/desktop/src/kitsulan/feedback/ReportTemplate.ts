// SPDX-License-Identifier: AGPL-3.0-or-later
// Только идентификатор запущенной сборки. Данные устройства и журналы не собираем.
export function reportTemplate(build: string | undefined, locale: string): string {
	const version = build && /^[a-zA-Z0-9._-]{1,64}$/.test(build) ? build : 'dev';
	const ru = locale.toLowerCase().startsWith('ru');
	return [
		(ru ? 'Сборка клиента' : 'Client build') + ' KitsuLAN — ' + version,
		ru ? 'Браузер или приложение и ОС — ' : 'Browser or app and OS — ',
		ru ? 'Как часто повторяется — ' : 'Frequency — ',
		'',
		ru ? 'Шаги для повторения' : 'Steps to reproduce',
		'1. ',
		'2. ',
		'',
		ru ? 'Ожидаемый результат — ' : 'Expected result — ',
		ru ? 'Фактический результат — ' : 'Actual result — ',
	].join('\n');
}

// Редактор может убрать пробелы в концах строк и изменить переносы.
export function isUnchangedReport(content: string, template: string): boolean {
	const normalize = (text: string) => text.replace(/\s+/gu, ' ').trim();
	return normalize(content) === normalize(template);
}
