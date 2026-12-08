#!/usr/bin/env node
// SPDX-License-Identifier: AGPL-3.0-or-later
// Сценарии клиента в headless Chrome через CDP (Р333): прогон не зависит от того, видно ли окно, и годится
// для сравнений «до/после». Нужен профилирующий клиент (`KITSULAN_PROFILE=1`, см. README) и Chrome.
// Отрисовка в headless программная: абсолютные числа не сравнимы с окном, сравнимы варианты между собой.
//
//   node tools/client-bench/headless.mjs --channel /channels/<сообщество>/<канал> --runs 3 \
//     [--css файл.css] [--scenarios scroll,switchChannels] [--label имя] [--out итог.json]
//     [--collect имя,имя] — после прогона забрать из окна аккаунта глобальные значения (диагностика)
//     [--compiler on|off] — проба React Compiler: какую версию функций взять (сборка с KITSULAN_REACT_COMPILER=1)
//
// Профиль Chrome — отдельный каталог (`--profile`, по умолчанию рядом с итогом): вход сохраняется между
// прогонами. Вход — под `--account` (по умолчанию bench) с паролем из services/core/tmp/test-accounts.md:
// пароль уходит прямо в страницу и нигде не печатается. Без зависимостей — WebSocket и fetch из Node.

import {readFileSync, writeFileSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';

import {accountPassword, connect, evaluate, FRAME, launchChrome, openChannel, signIn, sleep} from './cdp.mjs';

function parseArgs(argv) {
	const args = {
		url: 'http://localhost:3001',
		runs: 3,
		scenarios: 'idle,typing,scroll,switchChannels,members',
		account: 'bench',
		label: '',
		width: 1440,
		height: 900,
		chrome: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
	};
	for (let i = 2; i < argv.length; i += 2) {
		const key = argv[i].replace(/^--/, '');
		args[key] = argv[i + 1];
	}
	if (!args.channel) throw new Error('нужен --channel /channels/<сообщество>/<канал>');
	args.runs = Number(args.runs);
	args.out ??= join(process.cwd(), `headless-${Date.now()}.json`);
	args.profile ??= join(dirname(resolve(args.out)), 'chrome-profile');
	return args;
}

async function main() {
	const args = parseArgs(process.argv);
	const css = args.css ? readFileSync(args.css, 'utf8') : '';
	const scenarios = args.scenarios.split(',');
	const {stop, port} = await launchChrome(args);
	try {
		const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
		const page = targets.find((target) => target.type === 'page');
		const cdp = connect(page.webSocketDebuggerUrl);
		await cdp.ready;
		await cdp.send('Page.enable');
		await cdp.send('Runtime.enable');
		await cdp.send('Page.navigate', {url: args.url});
		await sleep(3000);
		if (await signIn(cdp, args.account, accountPassword(args.account))) await sleep(3000);
		if (args.compiler) {
			// Проба React Compiler (Р333): флаг читается при загрузке окна — выставить и перезагрузить.
			await openChannel(cdp, args.channel, '');
			await evaluate(cdp, `(${FRAME}).contentWindow.__kitsulanPerf.setCompiler(${args.compiler === 'on'})`);
		}
		const runs = [];
		for (let run = 1; run <= args.runs; run++) {
			await openChannel(cdp, args.channel, css);
			const results = [];
			for (const name of scenarios) {
				const result = await evaluate(cdp, `(${FRAME}).contentWindow.__kitsulanPerf.${name}()`);
				results.push(result);
				process.stderr.write(`прогон ${run}: ${name} — ${result.wallMs} мс ${result.note ?? ''}\n`);
			}
			const collected = args.collect
				? await evaluate(
						cdp,
						`(() => { const w = (${FRAME}).contentWindow; return Object.fromEntries(${JSON.stringify(args.collect.split(','))}.map((name) => [name, w[name] ?? null])); })()`,
					)
				: undefined;
			const compiler = await evaluate(cdp, `(${FRAME}).contentWindow.__kitsulanPerf.compiler?.() ?? null`);
			runs.push({run, compiler, scenarios: results, ...(args.collect ? {collected} : {})});
		}
		const report = {label: args.label, css: args.css ?? null, channel: args.channel, at: new Date().toISOString(), runs};
		writeFileSync(args.out, JSON.stringify(report, null, 2));
		printSummary(report);
		cdp.close();
	} finally {
		await stop();
	}
}

function median(values) {
	const sorted = values.filter((value) => typeof value === 'number').sort((a, b) => a - b);
	return sorted.length === 0 ? null : sorted[Math.floor(sorted.length / 2)];
}

function printSummary(report) {
	const names = report.runs[0]?.scenarios.map((scenario) => scenario.name) ?? [];
	const compiler = report.runs.map((run) => run.compiler).join(',');
	console.log(`${report.label || 'прогон'}: ${report.runs.length} прогона, медианы (компилятор: ${compiler})`);
	for (const name of names) {
		const all = report.runs.map((run) => run.scenarios.find((scenario) => scenario.name === name));
		const pick = (get) => median(all.map(get));
		console.log(
			[
				name.padEnd(15),
				`коммиты ${pick((s) => s.commits.sum)} мс`,
				`долгие ${pick((s) => s.longTasks?.count)} / ${pick((s) => s.longTasks?.sum)} мс`,
				`кадры>50 ${pick((s) => s.frames.over50)}`,
				`кадр p95 ${pick((s) => s.frames.p95)}`,
				all[0].samples ? `мера p50 ${pick((s) => s.samples?.p50)} p95 ${pick((s) => s.samples?.p95)}` : '',
			].join(' | '),
		);
	}
}

main().catch((error) => {
	console.error(error.message);
	process.exit(1);
});
