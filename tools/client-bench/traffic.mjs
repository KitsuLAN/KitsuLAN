#!/usr/bin/env node
// SPDX-License-Identifier: AGPL-3.0-or-later
// Замер трафика клиента (Р367): `bench` в headless Chrome открывает канал, рядом 10 минут работает бот
// (`traffic_bot.exs`), потом окно листает канал вверх. Записываются все кадры шлюза в обе стороны (с
// содержимым) и HTTP-ответы по видам; разбор — `traffic_report.exs`. Нужен профилирующий клиент
// (`KITSULAN_PROFILE=1`, см. README) на стенде fresh и Chrome.
//
//   node tools/client-bench/traffic.mjs --out <каталог> [--seconds 600] [--scroll 1000]
//     [--channel /channels/<сообщество>/<канал>] — по умолчанию «Большая нора» #общий (фокус бота)
//     [--url http://localhost:3001] [--container kitsulan-fresh-core-1] [--label имя]
//
// В каталоге: `frames.jsonl` — кадры шлюза (`t` — мс от начала, `phase`, `dir`, `socket`, `data` —
// base64), `http.jsonl` — ответы (адрес без запроса, длинные части пути — `:id`; подсказка размера
// картинки — `hint`), `run.json` — фазы, итог бота и счётчик ядра клиента (`__kitsulanPerf.traffic()`)
// по фазам. Кеш браузера в начале чистится — как первый заход; вход сохраняется в профиле Chrome
// (`--profile`). Окно листает канал само: сценарий `scroll` профилировщика в пробном прогоне после фазы
// бота историю не догрузил.

import {spawn} from 'node:child_process';
import {mkdirSync, writeFileSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {accountPassword, connect, evaluate, FRAME, launchChrome, openChannel, signIn, sleep} from './cdp.mjs';

const here = dirname(fileURLToPath(import.meta.url));

function parseArgs(argv) {
	const args = {
		url: 'http://localhost:3001',
		channel: '/channels/124652614712295424/124652614724878338',
		seconds: 600,
		scroll: 1000,
		account: 'bench',
		container: 'kitsulan-fresh-core-1',
		label: '',
		width: 1440,
		height: 900,
		chrome: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
	};
	for (let i = 2; i < argv.length; i += 2) {
		args[argv[i].replace(/^--/, '')] = argv[i + 1];
	}
	if (!args.out) throw new Error('нужен --out <каталог>');
	args.out = resolve(args.out);
	args.seconds = Number(args.seconds);
	args.scroll = Number(args.scroll);
	args.profile ??= join(dirname(args.out), 'chrome-profile-traffic');
	return args;
}

/** Подсказка размера картинки из запроса (`width`, `height`, `still`) — без паспорта и прочего. */
function sizeHint(url) {
	const params = new URL(url).searchParams;
	const hint = ['width', 'height', 'still'].filter((key) => params.has(key)).map((key) => `${key}=${params.get(key)}`);
	return hint.length > 0 ? hint.join('&') : undefined;
}

/** Адрес без запроса и фрагмента; длинные и числовые части пути — `:id` (хеши, билеты, id). */
function pathClass(url) {
	const parsed = new URL(url);
	const path = parsed.pathname
		.split('/')
		.map((part) => (part.length > 24 || /^\d{6,}$/.test(part) ? ':id' : part))
		.join('/');
	return `${parsed.origin}${path}`;
}

function run(command, args, quiet = false) {
	return new Promise((done, reject) => {
		const child = spawn(command, args, {stdio: ['ignore', 'pipe', quiet ? 'ignore' : 'inherit']});
		let output = '';
		child.stdout.on('data', (chunk) => {
			output += chunk;
			if (!quiet) process.stderr.write(chunk);
		});
		child.on('error', reject);
		child.on('exit', (code) => (code === 0 ? done(output) : reject(new Error(`${command}: код ${code}`))));
	});
}

// Бот работает на узле сам по себе: долгий вызов `rpc` кластер обрывает. Итог — файл в контейнере.
async function bot(args) {
	const out = '/tmp/traffic-bot.json';
	await run('docker', ['cp', join(here, 'traffic_bot.exs'), `${args.container}:/tmp/traffic-bot.exs`]);
	await run('docker', [
		'exec',
		args.container,
		'bin/kitsulan',
		'rpc',
		`Code.eval_file("/tmp/traffic-bot.exs"); ClientBench.TrafficBot.start(${args.seconds}, "${out}")`,
	]);
	await sleep(args.seconds * 1000);
	for (let i = 0; i < 60; i++) {
		try {
			return JSON.parse(await run('docker', ['exec', args.container, 'cat', out], true));
		} catch {
			await sleep(2000);
		}
	}
	throw new Error('бот не отчитался');
}

/** Листать канал вверх, пока окно не покажет `target` разных сообщений или 10 с не будет новых. */
function scrollHistory(cdp, target) {
	return evaluate(
		cdp,
		`(async () => {
			const d = (${FRAME}).contentDocument;
			const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
			const seen = new Set();
			const started = performance.now();
			let grewAt = started;
			let steps = 0;
			while (seen.size < ${target} && performance.now() - grewAt < 10000) {
				const scroller = d.querySelector('[data-flx="channel.messages.scroller"]');
				const before = seen.size;
				if (scroller) {
					scroller.scrollTop = Math.max(0, scroller.scrollTop - scroller.clientHeight * 0.8);
					steps += 1;
				}
				await sleep(300);
				for (const node of d.querySelectorAll('[data-flx="channel.messages.scroller"] [data-message-id]')) {
					seen.add(node.dataset.messageId);
				}
				if (seen.size > before) grewAt = performance.now();
			}
			const wallMs = Math.round(performance.now() - started);
			return {seen: seen.size, steps, wallMs, note: \`сообщений: \${seen.size}, шагов: \${steps}\`};
		})()`,
	);
}

async function main() {
	const args = parseArgs(process.argv);
	mkdirSync(args.out, {recursive: true});
	const {stop, port} = await launchChrome(args);
	const started = Date.now();
	const frames = [];
	const http = [];
	const phases = [];
	const coreTraffic = {};
	let phase = 'load';
	try {
		const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
		const cdp = connect(targets.find((target) => target.type === 'page').webSocketDebuggerUrl);
		await cdp.ready;

		// Сокеты шлюза (основной и запасной) по requestId; кадры только двоичные — текстовых шлюз не шлёт.
		const sockets = new Map();
		cdp.on('Network.webSocketCreated', ({requestId, url}) => {
			if (new URL(url).pathname.endsWith('/gateway')) sockets.set(requestId, sockets.size);
		});
		const frame = (dir) => ({requestId, response}) => {
			if (!sockets.has(requestId) || response.opcode !== 2) return;
			frames.push({t: Date.now() - started, phase, dir, socket: sockets.get(requestId), data: response.payloadData});
		};
		cdp.on('Network.webSocketFrameReceived', frame('in'));
		cdp.on('Network.webSocketFrameSent', frame('out'));

		const requests = new Map();
		cdp.on('Network.requestWillBeSent', ({requestId, request, type}) => {
			if (!/^https?:/.test(request.url)) return;
			const upload = (request.postDataEntries ?? []).reduce(
				(sum, entry) => sum + (entry.bytes ? Buffer.from(entry.bytes, 'base64').length : 0),
				0,
			);
			requests.set(requestId, {
				phase,
				type,
				url: pathClass(request.url),
				hint: sizeHint(request.url),
				method: request.method,
				upload,
			});
		});
		cdp.on('Network.responseReceived', ({requestId, type, response}) => {
			const request = requests.get(requestId);
			if (!request) return;
			const headers = Object.fromEntries(
				Object.entries(response.headers).map(([name, value]) => [name.toLowerCase(), value]),
			);
			Object.assign(request, {
				type,
				mime: response.mimeType,
				status: response.status,
				encoding: headers['content-encoding'] ?? null,
				cached: Boolean(response.fromDiskCache || response.fromServiceWorker || response.fromPrefetchCache),
			});
		});
		cdp.on('Network.loadingFinished', ({requestId, encodedDataLength}) => {
			const request = requests.get(requestId);
			if (!request) return;
			requests.delete(requestId);
			http.push({...request, bytes: encodedDataLength});
		});
		cdp.on('Network.loadingFailed', ({requestId}) => requests.delete(requestId));

		await cdp.send('Page.enable');
		await cdp.send('Runtime.enable');
		await cdp.send('Network.enable', {maxPostDataSize: 1 << 20});
		await cdp.send('Network.clearBrowserCache');

		const mark = async (name, startedAt) => {
			phases.push({name, startMs: startedAt - started, endMs: Date.now() - started});
			coreTraffic[name] = await evaluate(cdp, `(${FRAME}).contentWindow.__kitsulanPerf?.traffic?.() ?? null`);
		};

		let at = Date.now();
		await cdp.send('Page.navigate', {url: args.url});
		await sleep(3000);
		if (await signIn(cdp, args.account, accountPassword(args.account))) await sleep(3000);
		await openChannel(cdp, args.channel, '');
		await mark('load', at);
		process.stderr.write(`загрузка: ${frames.length} кадров, ${http.length} ответов\n`);

		phase = 'bot';
		at = Date.now();
		const botSummary = await bot(args);
		await sleep(2000);
		await mark('bot', at);
		process.stderr.write(`бот: ${JSON.stringify(botSummary.done)}\n`);

		phase = 'scroll';
		at = Date.now();
		const scrolled = await scrollHistory(cdp, args.scroll);
		await sleep(3000);
		await mark('scroll', at);
		process.stderr.write(`листание: ${scrolled.note}, ${Math.round(scrolled.wallMs / 1000)} с\n`);

		cdp.close();
		writeFileSync(join(args.out, 'frames.jsonl'), frames.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
		writeFileSync(join(args.out, 'http.jsonl'), http.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
		const report = {
			label: args.label,
			url: args.url,
			channel: args.channel,
			at: new Date(started).toISOString(),
			sockets: sockets.size,
			phases,
			bot: botSummary,
			scroll: {target: args.scroll, ...scrolled},
			coreTraffic,
		};
		writeFileSync(join(args.out, 'run.json'), JSON.stringify(report, null, 2));
		console.log(`записано: ${frames.length} кадров шлюза, ${http.length} ответов HTTP → ${args.out}`);
	} finally {
		await stop();
	}
}

main().catch((error) => {
	console.error(error.message);
	process.exit(1);
});
