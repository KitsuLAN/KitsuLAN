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

import {spawn} from 'node:child_process';
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {createServer} from 'node:net';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');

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

function accountPassword(account) {
	const text = readFileSync(join(root, 'services/core/tmp/test-accounts.md'), 'utf8');
	for (const line of text.split('\n')) {
		if (line.startsWith(`- ${account} (`)) {
			const match = /пароль `([^`]+)`/.exec(line);
			if (match) return match[1];
		}
	}
	throw new Error(`нет учётки ${account} в test-accounts.md`);
}

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

/** Свободный порт на 127.0.0.1: занять и отпустить. */
function freePort() {
	return new Promise((done, reject) => {
		const server = createServer();
		server.on('error', reject);
		server.listen(0, '127.0.0.1', () => {
			const {port} = server.address();
			server.close(() => done(port));
		});
	});
}

async function launchChrome(args) {
	mkdirSync(args.profile, {recursive: true});
	const port = await freePort();
	const chrome = spawn(
		args.chrome,
		[
			'--headless=new',
			`--remote-debugging-port=${port}`,
			`--user-data-dir=${args.profile}`,
			`--window-size=${args.width},${args.height}`,
			'--lang=ru',
			'--no-first-run',
			'--no-default-browser-check',
			'--disable-background-timer-throttling',
			'--disable-renderer-backgrounding',
			'about:blank',
		],
		{stdio: 'ignore'},
	);
	const exited = new Promise((done) => chrome.once('exit', done));
	const stop = async () => {
		chrome.kill();
		await exited;
	};
	for (let i = 0; i < 100; i++) {
		try {
			await fetch(`http://127.0.0.1:${port}/json/version`);
			return {stop, port};
		} catch {
			await sleep(100);
		}
	}
	await stop();
	throw new Error('Chrome не открыл порт отладки');
}

function connect(url) {
	const socket = new WebSocket(url);
	let next = 0;
	const pending = new Map();
	socket.onmessage = (event) => {
		const message = JSON.parse(event.data);
		if (message.id && pending.has(message.id)) {
			const {resolve: done, reject} = pending.get(message.id);
			pending.delete(message.id);
			if (message.error) reject(new Error(message.error.message));
			else done(message.result);
		}
	};
	const ready = new Promise((done, reject) => {
		socket.onopen = done;
		socket.onerror = reject;
	});
	const send = (method, params = {}) =>
		new Promise((done, reject) => {
			const id = ++next;
			pending.set(id, {resolve: done, reject});
			socket.send(JSON.stringify({id, method, params}));
		});
	return {ready, send, close: () => socket.close()};
}

async function evaluate(cdp, expression) {
	const result = await cdp.send('Runtime.evaluate', {expression, awaitPromise: true, returnByValue: true});
	if (result.exceptionDetails) {
		throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
	}
	return result.result.value;
}

// Окно аккаунта — видимый фрейм оболочки.
const FRAME = `[...document.querySelectorAll('iframe')].find((f) => getComputedStyle(f).visibility === 'visible')`;

async function waitFor(cdp, check, timeoutMs, what) {
	const deadline = Date.now() + timeoutMs;
	while (Date.now() < deadline) {
		if (await evaluate(cdp, `(() => { try { return Boolean(${check}); } catch { return false; } })()`)) return;
		await sleep(250);
	}
	throw new Error(`не дождались: ${what}`);
}

/** Войти, если окно на экране входа. Пароль — аргументом функции в странице. */
async function signIn(cdp, account, password) {
	await waitFor(cdp, `${FRAME}?.contentWindow?.location?.pathname`, 30000, 'окно аккаунта');
	const path = await evaluate(cdp, `${FRAME}.contentWindow.location.pathname`);
	if (!path.startsWith('/login')) return false;
	const step = `async (account, password) => {
		const frame = ${FRAME};
		const w = frame.contentWindow, d = frame.contentDocument;
		const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
		const button = (re) => [...d.querySelectorAll('button')].find((b) => re.test(b.textContent));
		for (let i = 0; i < 40 && !d.querySelector('input[type=password]'); i++) {
			(button(/другой аккаунт|another account/i) ?? button(/по имени|username/i))?.click();
			await sleep(500);
		}
		const set = (input, value) => {
			Object.getOwnPropertyDescriptor(w.HTMLInputElement.prototype, 'value').set.call(input, value);
			input.dispatchEvent(new w.Event('input', {bubbles: true}));
		};
		set(d.querySelector('input[type=text], input[type=email], input:not([type])'), account);
		set(d.querySelector('input[type=password]'), password);
		await sleep(200);
		button(/^\\s*(Войти|Log in|Sign in)\\s*$/i)?.click();
		for (let i = 0; i < 40 && w.location.pathname.startsWith('/login'); i++) await sleep(500);
		return w.location.pathname;
	}`;
	const global = await cdp.send('Runtime.evaluate', {expression: 'globalThis'});
	const result = await cdp.send('Runtime.callFunctionOn', {
		functionDeclaration: step,
		objectId: global.result.objectId,
		arguments: [{value: account}, {value: password}],
		awaitPromise: true,
		returnByValue: true,
	});
	if (result.exceptionDetails) throw new Error('вход не удался');
	const after = result.result.value;
	if (after.startsWith('/login')) throw new Error('вход не удался: окно осталось на входе');
	return true;
}

async function openChannel(cdp, channel, css) {
	await evaluate(cdp, `(${FRAME}).contentWindow.location.href = ${JSON.stringify(channel)}`);
	await sleep(1000);
	await waitFor(
		cdp,
		`${FRAME}.contentWindow.__kitsulanPerf && ${FRAME}.contentDocument.querySelectorAll('[data-flx="channel.messages.scroller"] [data-message-id]').length > 0`,
		30000,
		'канал с сообщениями',
	);
	// Каждый прогон — с низа канала: Fluxer запоминает позицию (прогон прокрутки кончается высоко в истории,
	// `jumps` уводит к старым сообщениям), и без этого следующий прогон начинается не там.
	await evaluate(
		cdp,
		`(async () => {
			const d = (${FRAME}).contentDocument;
			d.querySelector('[data-flx="channel.messages.jump-to-present-bar.new-messages-bar-action"]')?.click();
			for (let i = 0; i < 40 && d.querySelector('[data-flx="channel.messages.jump-to-present-bar"]'); i++) {
				await new Promise((r) => setTimeout(r, 250));
			}
			const scroller = d.querySelector('[data-flx="channel.messages.scroller"]');
			if (scroller) scroller.scrollTop = scroller.scrollHeight;
		})()`,
	);
	if (css) {
		await evaluate(
			cdp,
			`(() => { const d = (${FRAME}).contentDocument; const s = d.createElement('style'); s.textContent = ${JSON.stringify(css)}; d.head.appendChild(s); })()`,
		);
	}
	// Дать окну догрузить ленивые куски и успокоиться.
	await sleep(8000);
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
