// SPDX-License-Identifier: AGPL-3.0-or-later
// Общее для сценариев в headless Chrome через CDP (Р333, Р367): запуск Chrome, протокол, вход `bench` и
// открытие канала. Без зависимостей — WebSocket и fetch из Node.

import {spawn} from 'node:child_process';
import {mkdirSync, readFileSync} from 'node:fs';
import {createServer} from 'node:net';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');

/** Пароль учётки из services/core/tmp/test-accounts.md: уходит прямо в страницу, нигде не печатается. */
export function accountPassword(account) {
	const text = readFileSync(join(root, 'services/core/tmp/test-accounts.md'), 'utf8');
	for (const line of text.split('\n')) {
		if (line.startsWith(`- ${account} (`)) {
			const match = /пароль `([^`]+)`/.exec(line);
			if (match) return match[1];
		}
	}
	throw new Error(`нет учётки ${account} в test-accounts.md`);
}

export const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

/** Свободный порт на 127.0.0.1: занять и отпустить. */
export function freePort() {
	return new Promise((done, reject) => {
		const server = createServer();
		server.on('error', reject);
		server.listen(0, '127.0.0.1', () => {
			const {port} = server.address();
			server.close(() => done(port));
		});
	});
}

export async function launchChrome(args) {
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

export function connect(url) {
	const socket = new WebSocket(url);
	let next = 0;
	const pending = new Map();
	const listeners = new Map();
	socket.onmessage = (event) => {
		const message = JSON.parse(event.data);
		if (message.method) {
			for (const listener of listeners.get(message.method) ?? []) listener(message.params);
			return;
		}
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
	/** Событие CDP (`Network.webSocketFrameReceived` и т. п.) — всем подписчикам по порядку. */
	const on = (method, listener) => listeners.set(method, [...(listeners.get(method) ?? []), listener]);
	return {ready, send, on, close: () => socket.close()};
}

export async function evaluate(cdp, expression) {
	const result = await cdp.send('Runtime.evaluate', {expression, awaitPromise: true, returnByValue: true});
	if (result.exceptionDetails) {
		throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
	}
	return result.result.value;
}

// Окно аккаунта — видимый фрейм оболочки.
export const FRAME = `[...document.querySelectorAll('iframe')].find((f) => getComputedStyle(f).visibility === 'visible')`;

export async function waitFor(cdp, check, timeoutMs, what) {
	const deadline = Date.now() + timeoutMs;
	while (Date.now() < deadline) {
		if (await evaluate(cdp, `(() => { try { return Boolean(${check}); } catch { return false; } })()`)) return;
		await sleep(250);
	}
	throw new Error(`не дождались: ${what}`);
}

/** Войти, если окно на экране входа. Пароль — аргументом функции в странице. */
export async function signIn(cdp, account, password) {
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

export async function openChannel(cdp, channel, css) {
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
