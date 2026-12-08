// SPDX-License-Identifier: AGPL-3.0-or-later
// Замеры клиента (Р333): сборщик метрик и сценарии интерфейса. Есть только в профилирующей сборке
// (`KITSULAN_PROFILE=1`): `window.__kitsulanPerf`, сочетание Ctrl+Alt+Shift+P — все сценарии подряд.
// Одни и те же сценарии идут в Chrome и в окне Tauri; итог — в консоль, `__kitsulanPerf.last` и, в
// приложении, оболочке (`perf-report`), которая пишет его в файл `KITSULAN_PERF_OUT`.
//
// Метрики сценария: время целиком; коммиты React (`<Profiler>` вокруг корня, `PerfProfiler`); кадры —
// промежутки между `requestAnimationFrame`; долгие задачи и Event Timing — где браузер их умеет (Chrome);
// куча JS — `performance.memory` (Chrome).

import Channels from '@app/features/channel/state/Channels';
import GatewaySessions from '@app/features/gateway/transport/GatewaySessionPool';
import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {transitionTo} from '@app/features/navigation/utils/RouterUtils';
import type {TrafficRow} from '@app/kitsulan/gateway/GatewayTraffic';
import {KitsulanGatewaySocket} from '@app/kitsulan/gateway/KitsulanGatewaySocket';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import {COMPILER_FLAG_KEY, compilerEnabled} from '@app/kitsulan/perf/CompilerGate';
import {commits} from '@app/kitsulan/perf/PerfCommits';
import {type ComponentCost, startBreakdown, stopBreakdown} from '@app/kitsulan/perf/PerfHook';
import {postToShell} from '@app/kitsulan/shell/FrameLink';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';

interface Series {
	readonly count: number;
	readonly sum: number;
	readonly p50: number;
	readonly p95: number;
	readonly max: number;
}

export interface ScenarioResult {
	readonly name: string;
	readonly wallMs: number;
	readonly commits: Series;
	readonly frames: Series & {readonly over50: number};
	readonly longTasks: Series | null;
	readonly events: Series | null;
	/** Своя мера сценария: задержка нажатия, время смены канала. */
	readonly samples: Series | null;
	readonly heapMb: number | null;
	readonly note?: string;
}

export interface PerfReport {
	readonly build: string | undefined;
	readonly userAgent: string;
	readonly at: string;
	readonly path: string;
	/** Размер окна в конце прогона: раскладка Fluxer от него зависит. */
	readonly viewport: string;
	readonly scenarios: ReadonlyArray<ScenarioResult>;
}

const round = (value: number): number => Math.round(value * 10) / 10;

function series(values: ReadonlyArray<number>): Series {
	if (values.length === 0) return {count: 0, sum: 0, p50: 0, p95: 0, max: 0};
	const sorted = [...values].sort((a, b) => a - b);
	const at = (q: number) => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];
	return {
		count: sorted.length,
		sum: round(sorted.reduce((total, value) => total + value, 0)),
		p50: round(at(0.5)),
		p95: round(at(0.95)),
		max: round(sorted[sorted.length - 1]),
	};
}

const supports = (type: string): boolean =>
	typeof PerformanceObserver !== 'undefined' && PerformanceObserver.supportedEntryTypes.includes(type);

const nextFrame = (): Promise<number> => new Promise((resolve) => requestAnimationFrame(resolve));
const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

async function frames(count: number): Promise<void> {
	for (let i = 0; i < count; i++) await nextFrame();
}

/** Ждать условие не дольше `timeoutMs`; `true` — дождались. */
async function until(check: () => boolean, timeoutMs: number): Promise<boolean> {
	const deadline = performance.now() + timeoutMs;
	while (performance.now() < deadline) {
		if (check()) return true;
		await nextFrame();
	}
	return check();
}

function heapMb(): number | null {
	const memory = (performance as Performance & {memory?: {usedJSHeapSize: number}}).memory;
	return memory ? round(memory.usedJSHeapSize / 1024 / 1024) : null;
}

/** Замер одного сценария: всё, что случилось между началом и концом `body`. */
async function measure(
	name: string,
	body: (samples: Array<number>) => Promise<string | undefined>,
): Promise<ScenarioResult> {
	const frameGaps: Array<number> = [];
	const longTasks: Array<number> = [];
	const events: Array<number> = [];
	const samples: Array<number> = [];
	let running = true;
	let last = await nextFrame();
	const loop = (now: number) => {
		frameGaps.push(now - last);
		last = now;
		if (running) requestAnimationFrame(loop);
	};
	requestAnimationFrame(loop);
	const observers: Array<PerformanceObserver> = [];
	if (supports('longtask')) {
		const observer = new PerformanceObserver((list) => {
			for (const entry of list.getEntries()) longTasks.push(entry.duration);
		});
		observer.observe({type: 'longtask'});
		observers.push(observer);
	}
	if (supports('event')) {
		const observer = new PerformanceObserver((list) => {
			for (const entry of list.getEntries()) events.push(entry.duration);
		});
		observer.observe({type: 'event', durationThreshold: 16} as PerformanceObserverInit);
		observers.push(observer);
	}
	const start = performance.now();
	let note: string | undefined;
	try {
		note = await body(samples);
	} catch (error) {
		note = `ошибка: ${String(error)}`;
	}
	const end = performance.now();
	await frames(2);
	running = false;
	for (const observer of observers) observer.disconnect();
	return {
		name,
		wallMs: round(end - start),
		commits: series(commits.filter((commit) => commit.at >= start && commit.at <= end).map((c) => c.duration)),
		frames: {...series(frameGaps), over50: frameGaps.filter((gap) => gap > 50).length},
		longTasks: supports('longtask') ? series(longTasks) : null,
		events: supports('event') ? series(events) : null,
		samples: samples.length > 0 ? series(samples) : null,
		heapMb: heapMb(),
		note,
	};
}

const COMPOSER = '[data-flx="lexical.composer.lexical-composer-input.composer-inner.editable"]';
const SCROLLER = '[data-flx="channel.messages.scroller"]';
const MESSAGE = '[data-message-id]';
const MEMBERS = '[data-flx="channel.member-list-container.member-list-scroller"]';

const TEXT = 'Проверка набора текста в длинном канале, the quick brown fox jumps over the lazy dog. ';

/**
 * Набор `count` знаков в поле сообщения; задержка — от вставки знака до следующего кадра. Не отправляет.
 * В заметке — сколько прошло с загрузки окна, самый долгий знак и что грузилось за время набора.
 */
async function typing(count = 200): Promise<ScenarioResult> {
	return measure('typing', async (samples) => {
		const composer = document.querySelector<HTMLElement>(COMPOSER);
		if (!composer) return 'нет поля сообщения';
		composer.focus();
		await frames(2);
		const since = Math.round(performance.now());
		const before = new Set(performance.getEntriesByType('resource').map((entry) => entry.name));
		for (let i = 0; i < count; i++) {
			const start = performance.now();
			document.execCommand('insertText', false, TEXT[i % TEXT.length]);
			await nextFrame();
			samples.push(performance.now() - start);
		}
		document.execCommand('selectAll');
		document.execCommand('delete');
		const slowest = samples.indexOf(Math.max(...samples));
		const loaded = performance
			.getEntriesByType('resource')
			.filter((entry) => !before.has(entry.name))
			.map((entry) => `${new URL(entry.name).pathname.split('/').pop()} ${Math.round(entry.duration)}мс`);
		return `с загрузки окна ${since} мс; самый долгий — знак ${slowest + 1}; загрузки: ${loaded.join(', ') || 'нет'}`;
	});
}

/**
 * Прокрутка канала вверх, пока не пройдём `target` сообщений или не упрёмся в начало. Нет новых
 * сообщений — ждём подгрузку до 5 с; три таких ожидания подряд без толку — конец.
 */
async function scroll(target = 2000, maxSteps = 600): Promise<ScenarioResult> {
	return measure('scroll', async (samples) => {
		const scroller = document.querySelector<HTMLElement>(SCROLLER);
		if (!scroller) return 'нет списка сообщений';
		const seen = new Set<string>();
		const collect = () => {
			for (const node of scroller.querySelectorAll<HTMLElement>(MESSAGE)) {
				const id = node.dataset.messageId;
				if (id) seen.add(id);
			}
		};
		collect();
		let fruitless = 0;
		let loads = 0;
		for (let step = 0; step < maxSteps && seen.size < target; step++) {
			const before = seen.size;
			scroller.scrollTop = Math.max(0, scroller.scrollTop - scroller.clientHeight * 0.8);
			await frames(2);
			collect();
			if (seen.size > before) {
				fruitless = 0;
				continue;
			}
			// Листаем уже подгруженное — новых id и не должно быть.
			if (scroller.scrollTop > scroller.clientHeight) continue;
			// У верха новых нет — Fluxer догружает историю: ждём, время догрузки — в выборку.
			const waitStart = performance.now();
			const grew = await until(() => {
				collect();
				return seen.size > before;
			}, 5000);
			if (grew) {
				loads += 1;
				samples.push(performance.now() - waitStart);
				fruitless = 0;
			} else if (++fruitless >= 3) {
				break;
			}
		}
		return `пройдено сообщений: ${seen.size}, догрузок: ${loads}`;
	});
}

/** Текстовые каналы текущего сообщества с сообщениями, по порядку (адреса `/channels/<сообщество>/<канал>`). */
function guildChannelPaths(limit: number): Array<string> {
	const match = /^\/channels\/(\d+)\//.exec(location.pathname);
	if (!match) return [];
	const guildId = match[1];
	return Channels.getGuildChannels(guildId)
		.filter((channel) => channel.type === ChannelTypes.GUILD_TEXT && channel.lastMessageId !== null)
		.slice()
		.sort((a, b) => (a.position ?? 0) - (b.position ?? 0))
		.slice(0, limit)
		.map((channel) => `/channels/${guildId}/${channel.id}`);
}

/**
 * Смена каналов по кругу; время — от перехода до первого кадра с сообщениями нового канала. Fluxer рисует
 * канал синхронно, поэтому после каждого перехода — кадр: иначе все переходы сольются в одну задачу.
 */
async function switchChannels(count = 10, rounds = 3): Promise<ScenarioResult> {
	const paths = guildChannelPaths(count);
	const back = location.pathname;
	return measure('switch', async (samples) => {
		if (paths.length < 2) return 'в сообществе меньше двух текстовых каналов';
		for (let round = 0; round < rounds; round++) {
			for (const path of paths) {
				const start = performance.now();
				transitionTo(path);
				const shown = await until(
					() =>
						location.pathname === path &&
						(document.querySelector(SCROLLER)?.querySelectorAll(MESSAGE).length ?? 0) > 0,
					5000,
				);
				await nextFrame();
				samples.push(shown ? performance.now() - start : 5000);
				await frames(2);
			}
		}
		transitionTo(back);
		await until(() => location.pathname === back, 5000);
		return `каналов: ${paths.length}`;
	});
}

const JUMP = '[data-flx="channel.reply-preview.replied-text-preview.jump-to-replied-message.button"]';

/**
 * Переходы по ответам: на разной глубине канала — щелчок по цитате ответа, видно ли потом исходное
 * сообщение (адрес окна кончается его id). Проверка якоря прокрутки, а не скорости: в заметке — попадания и
 * промахи в пикселях от края списка.
 */
async function jumps(tries = 12): Promise<ScenarioResult> {
	return measure('jumps', async (samples) => {
		const scroller = document.querySelector<HTMLElement>(SCROLLER);
		if (!scroller) return 'нет списка сообщений';
		const misses: Array<number> = [];
		let hits = 0;
		for (let attempt = 0; attempt < tries; attempt++) {
			const box = scroller.getBoundingClientRect();
			const visible = [...scroller.querySelectorAll<HTMLElement>(JUMP)].filter((button) => {
				const rect = button.getBoundingClientRect();
				return rect.top > box.top && rect.bottom < box.bottom;
			});
			if (visible.length === 0) {
				scroller.scrollTop = Math.max(0, scroller.scrollTop - scroller.clientHeight);
				await sleep(800);
				continue;
			}
			const before = location.pathname;
			const start = performance.now();
			visible[visible.length - 1].click();
			await until(() => location.pathname !== before, 3000);
			await sleep(1500);
			const id = location.pathname.split('/').pop();
			// Сама статья сообщения: у цитаты в ответе тот же `data-message-id`.
			const target = id ? scroller.querySelector<HTMLElement>(`[role="article"][data-message-id="${id}"]`) : null;
			const rect = target?.getBoundingClientRect();
			const now = scroller.getBoundingClientRect();
			if (rect && rect.bottom > now.top && rect.top < now.bottom) {
				hits += 1;
				samples.push(performance.now() - start - 1500);
			} else {
				misses.push(rect ? Math.round(rect.top < now.top ? rect.top - now.top : rect.bottom - now.bottom) : Number.NaN);
			}
			scroller.scrollTop = Math.max(0, scroller.scrollTop - scroller.clientHeight);
			await sleep(800);
		}
		return `попаданий ${hits} из ${hits + misses.length}${misses.length ? `; промахи: ${misses.join(', ')}` : ''}`;
	});
}

/**
 * Якорь прокрутки: шаги по `step` пикселей вверх (с подгрузкой истории); после шага — положение полностью
 * видимого сообщения сразу и через два кадра. Сдвиг больше 2 px — прыжок: сообщения над экраном изменили
 * высоту, а якорь не удержал видимое. В выборке — размеры прыжков; в заметке — их число из шагов.
 */
async function anchor(steps = 80, step = 250): Promise<ScenarioResult> {
	return measure('anchor', async (samples) => {
		const scroller = document.querySelector<HTMLElement>(SCROLLER);
		if (!scroller) return 'нет списка сообщений';
		let checked = 0;
		for (let i = 0; i < steps; i++) {
			if (scroller.scrollTop <= 0) {
				// Наверху — ждём подгрузку истории: она сдвинет прокрутку.
				if (!(await until(() => scroller.scrollTop > 0, 5000))) break;
			}
			scroller.scrollTop = Math.max(0, scroller.scrollTop - step);
			const box = scroller.getBoundingClientRect();
			const reference = [...scroller.querySelectorAll<HTMLElement>(`[role="article"]${MESSAGE}`)].find((node) => {
				const rect = node.getBoundingClientRect();
				return rect.top >= box.top && rect.bottom <= box.bottom;
			});
			if (!reference) {
				await frames(2);
				continue;
			}
			const before = reference.getBoundingClientRect().top;
			await frames(2);
			await sleep(50);
			checked += 1;
			const shift = reference.getBoundingClientRect().top - before;
			if (Math.abs(shift) > 2) samples.push(Math.round(shift));
		}
		return `прыжков ${samples.length} из ${checked} шагов${samples.length ? `: ${samples.join(', ')}` : ''}`;
	});
}

/** Прокрутка списка участников (виртуализированного) до конца. */
async function members(maxSteps = 400): Promise<ScenarioResult> {
	return measure('members', async () => {
		const scroller = document.querySelector<HTMLElement>(MEMBERS);
		if (!scroller) return 'нет списка участников';
		scroller.scrollTop = 0;
		await frames(2);
		let steps = 0;
		for (; steps < maxSteps; steps++) {
			const before = scroller.scrollTop;
			scroller.scrollTop += scroller.clientHeight * 0.8;
			await frames(2);
			if (scroller.scrollTop === before) break;
		}
		scroller.scrollTop = 0;
		return `шагов: ${steps}`;
	});
}

/** Простой: что клиент делает, когда человек ничего не делает. */
async function idle(seconds = 10): Promise<ScenarioResult> {
	return measure('idle', async () => {
		await sleep(seconds * 1000);
		return undefined;
	});
}

const SCENARIOS = {idle, typing, scroll, switchChannels, members, jumps, anchor} as const;

/**
 * Какие компоненты съели время в сценарии: тот же сценарий с разбивкой коммитов по компонентам. Обход
 * дерева после каждого коммита сам стоит времени — числа сценария здесь не мерило, только порядок.
 */
async function breakdown(name: keyof typeof SCENARIOS, top = 25): Promise<Array<ComponentCost>> {
	startBreakdown();
	try {
		await SCENARIOS[name]();
	} finally {
		return stopBreakdown(top);
	}
}

/** Проба React Compiler (Р333): версия функций для следующей загрузки окна (`CompilerGate`). */
function setCompiler(enabled: boolean): void {
	const storage = getProtectedLocalStorage();
	if (enabled) storage?.removeItem(COMPILER_FLAG_KEY);
	else storage?.setItem(COMPILER_FLAG_KEY, 'off');
}

let last: PerfReport | null = null;
let running = false;

async function runAll(): Promise<PerfReport | null> {
	if (running) return null;
	running = true;
	try {
		const scenarios: Array<ScenarioResult> = [];
		scenarios.push(await idle());
		scenarios.push(await typing());
		scenarios.push(await scroll());
		scenarios.push(await switchChannels());
		scenarios.push(await members());
		const report: PerfReport = {
			build: import.meta.env.KITSULAN_CLIENT_BUILD,
			userAgent: navigator.userAgent,
			at: new Date().toISOString(),
			path: location.pathname,
			viewport: `${window.innerWidth}x${window.innerHeight}`,
			scenarios,
		};
		last = report;
		console.info('[kitsulan-perf]', JSON.stringify(report));
		postToShell({type: 'perf-report', json: JSON.stringify(report)});
		return report;
	} finally {
		running = false;
	}
}

/** Трафик шлюза сессии на переднем плане по видам кадров (Р367). */
function traffic(): Array<TrafficRow> {
	const socket = GatewaySessions.foregroundConnection.socket;
	return socket instanceof KitsulanGatewaySocket ? socket.traffic() : [];
}

/**
 * Экономия трафика (Р367): с аргументом — выбрать «Вкл» или «Выкл», как значок в панели пользователя (выбор
 * запоминает устройство); без аргумента — действует ли режим. Ядро узнаёт о смене сразу, без переподключения.
 */
function passive(on?: boolean): boolean {
	if (on !== undefined) PassiveMode.set(on);
	return PassiveMode.on;
}

export interface PerfApi {
	readonly runAll: typeof runAll;
	readonly idle: typeof idle;
	readonly typing: typeof typing;
	readonly scroll: typeof scroll;
	readonly switchChannels: typeof switchChannels;
	readonly members: typeof members;
	readonly jumps: typeof jumps;
	readonly anchor: typeof anchor;
	readonly breakdown: typeof breakdown;
	/** Какая версия функций сейчас: скомпилированная React Compiler или исходная. */
	readonly compiler: () => boolean;
	readonly setCompiler: typeof setCompiler;
	readonly last: () => PerfReport | null;
	readonly traffic: typeof traffic;
	readonly passive: typeof passive;
}

declare global {
	interface Window {
		__kitsulanPerf?: PerfApi;
	}
}

/** Поставить сборщик: окно получает `__kitsulanPerf` и сочетание Ctrl+Alt+Shift+P. */
export function installPerfHarness(): void {
	window.__kitsulanPerf = {
		runAll,
		idle,
		typing,
		scroll,
		switchChannels,
		members,
		jumps,
		anchor,
		breakdown,
		compiler: compilerEnabled,
		setCompiler,
		last: () => last,
		traffic,
		passive,
	};
	window.addEventListener('keydown', (event) => {
		if (event.code === 'KeyP' && event.ctrlKey && event.altKey && event.shiftKey) {
			event.preventDefault();
			void runAll();
		}
	});
}
