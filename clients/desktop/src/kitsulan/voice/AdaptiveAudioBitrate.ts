// SPDX-License-Identifier: AGPL-3.0-or-later
// Динамический битрейт микрофона (Ш7, Р263). Битрейт голосового канала — потолок; реальный выбирает
// отправитель по своему каналу: LiveKit пересылает поток без перекодирования, и подстроиться может
// только тот, кто говорит.
//
// Раз в секунду — статистика отправителя WebRTC: потери (remote-inbound-rtp), задержка
// (`roundTripTime`) и доступная полоса (`availableOutgoingBitrate` выбранной пары кандидатов). Плохо —
// ступень вниз сразу, но не чаще раза в 2 с; хорошо 10 с подряд — ступень вверх. Пол — 16 кбит/с:
// ниже Opus теряет разборчивость речи. FEC Opus и RED выключать не нужно — их ставит публикация, они
// и спасают речь при потерях.
//
// Ступени и пороги — первые; числа уточняются замером с Network Link Conditioner (Ш7а).

import {Logger} from '@app/features/platform/utils/AppLogger';

const logger = new Logger('AdaptiveAudioBitrate');

const LADDER_BPS = [128_000, 96_000, 64_000, 48_000, 32_000, 24_000, 16_000];
const FLOOR_BPS = 16_000;
const SAMPLE_MS = 1_000;
const DOWN_GAP_MS = 2_000;
const UP_AFTER_MS = 10_000;
const BAD_LOSS = 0.05;
const GOOD_LOSS = 0.01;
const BAD_RTT_S = 0.6;
const GOOD_RTT_S = 0.3;
// Звуку нужна полоса с запасом: RED почти удваивает поток, плюс заголовки пакетов.
const HEADROOM = 2.2;

/** Что видно о своём канале за последнюю секунду; `null` — WebRTC не сказал. */
export interface LinkSample {
	readonly loss: number | null;
	readonly rttSeconds: number | null;
	readonly availableBps: number | null;
}

export interface BitrateState {
	readonly capBps: number;
	readonly lastDownMs: number;
	readonly goodSinceMs: number | null;
}

/** Ступени под потолок канала: сам потолок, затем стандартные ниже него, до пола. */
function ladder(ceilingBps: number): Array<number> {
	const ceiling = Math.max(ceilingBps, FLOOR_BPS);
	return [ceiling, ...LADDER_BPS.filter((step) => step < ceiling && step >= FLOOR_BPS)];
}

export const initialBitrate = (ceilingBps: number): BitrateState => ({
	capBps: Math.max(ceilingBps, FLOOR_BPS),
	lastDownMs: Number.NEGATIVE_INFINITY,
	goodSinceMs: null,
});

/** Следующий битрейт по замеру: вниз — быстро, вверх — медленно. */
export function nextBitrate(state: BitrateState, sample: LinkSample, ceilingBps: number, nowMs: number): BitrateState {
	const steps = ladder(ceilingBps);
	const index = Math.max(
		0,
		steps.findIndex((step) => step <= state.capBps),
	);
	const cap = steps[index];
	const lower = steps[Math.min(index + 1, steps.length - 1)];
	const higher = steps[Math.max(index - 1, 0)];

	const bad =
		(sample.loss !== null && sample.loss > BAD_LOSS) ||
		(sample.rttSeconds !== null && sample.rttSeconds > BAD_RTT_S) ||
		(sample.availableBps !== null && sample.availableBps < cap * HEADROOM);
	const good =
		(sample.loss ?? 0) < GOOD_LOSS &&
		(sample.rttSeconds ?? 0) < GOOD_RTT_S &&
		(sample.availableBps === null || sample.availableBps >= higher * HEADROOM);

	if (bad) {
		if (nowMs - state.lastDownMs < DOWN_GAP_MS || cap === lower) {
			return {capBps: cap, lastDownMs: state.lastDownMs, goodSinceMs: null};
		}
		return {capBps: lower, lastDownMs: nowMs, goodSinceMs: null};
	}
	if (!good) return {capBps: cap, lastDownMs: state.lastDownMs, goodSinceMs: null};
	const goodSince = state.goodSinceMs ?? nowMs;
	if (cap < higher && nowMs - goodSince >= UP_AFTER_MS) {
		return {capBps: higher, lastDownMs: state.lastDownMs, goodSinceMs: nowMs};
	}
	return {capBps: cap, lastDownMs: state.lastDownMs, goodSinceMs: goodSince};
}

interface Counters {
	readonly packetsSent: number;
	readonly packetsLost: number;
}

/** Замер из `getStats()` отправителя: потери — за секунду, по счётчикам; задержка и полоса — как есть. */
function sampleOf(report: RTCStatsReport, previous: Counters | null): {sample: LinkSample; counters: Counters | null} {
	let packetsSent: number | null = null;
	let packetsLost: number | null = null;
	let fractionLost: number | null = null;
	let rttSeconds: number | null = null;
	let availableBps: number | null = null;
	report.forEach((stat: Record<string, unknown>) => {
		if (stat.type === 'outbound-rtp' && typeof stat.packetsSent === 'number') packetsSent = stat.packetsSent;
		if (stat.type === 'remote-inbound-rtp') {
			if (typeof stat.packetsLost === 'number') packetsLost = stat.packetsLost;
			if (typeof stat.fractionLost === 'number') fractionLost = stat.fractionLost;
			if (typeof stat.roundTripTime === 'number') rttSeconds = stat.roundTripTime;
		}
		if (
			stat.type === 'candidate-pair' &&
			(stat.nominated === true || stat.selected === true) &&
			typeof stat.availableOutgoingBitrate === 'number'
		) {
			availableBps = stat.availableOutgoingBitrate;
		}
	});
	const counters = packetsSent !== null && packetsLost !== null ? {packetsSent, packetsLost} : null;
	let loss: number | null = fractionLost;
	if (counters !== null && previous !== null) {
		const sent = counters.packetsSent - previous.packetsSent;
		const lost = counters.packetsLost - previous.packetsLost;
		if (sent > 0) loss = Math.max(0, Math.min(1, lost / (sent + Math.max(lost, 0))));
	}
	return {sample: {loss, rttSeconds, availableBps}, counters};
}

/**
 * Подстройка битрейта микрофона одной комнаты: голосовое подключение в окне одно (Р369), поэтому и
 * подстройка одна. `attach` — после публикации микрофона; отправитель сменился или закрылся —
 * подстройка останавливается сама.
 */
class AdaptiveAudioBitrate {
	private timer: ReturnType<typeof setInterval> | null = null;
	private sender: RTCRtpSender | null = null;
	private ceiling: () => number | undefined = () => undefined;
	private state: BitrateState | null = null;
	private counters: Counters | null = null;

	attach(sender: RTCRtpSender, ceiling: () => number | undefined): void {
		this.detach();
		this.sender = sender;
		this.ceiling = ceiling;
		const max = ceiling();
		this.state = max !== undefined ? initialBitrate(max) : null;
		this.timer = setInterval(() => void this.tick(), SAMPLE_MS);
	}

	detach(): void {
		if (this.timer !== null) clearInterval(this.timer);
		this.timer = null;
		this.sender = null;
		this.state = null;
		this.counters = null;
	}

	/** Потолок, который Fluxer сам ставит отправителю (смена битрейта канала), — с подстройкой. */
	effective(ceilingBps: number | undefined): number | undefined {
		if (ceilingBps === undefined || this.state === null) return ceilingBps;
		return Math.min(ceilingBps, this.state.capBps);
	}

	private async tick(): Promise<void> {
		const sender = this.sender;
		if (sender === null) return;
		if (sender.track === null || sender.transport?.state === 'closed') {
			this.detach();
			return;
		}
		const ceiling = this.ceiling();
		if (ceiling === undefined) return;
		try {
			const {sample, counters} = sampleOf(await sender.getStats(), this.counters);
			this.counters = counters;
			const before = this.state ?? initialBitrate(ceiling);
			const after = nextBitrate(before, sample, ceiling, performance.now());
			this.state = after;
			if (after.capBps !== before.capBps) await this.apply(sender, Math.min(after.capBps, ceiling), sample);
		} catch (error) {
			logger.debug('Не удалось подстроить битрейт микрофона', error);
		}
	}

	private async apply(sender: RTCRtpSender, maxBitrate: number, sample: LinkSample): Promise<void> {
		const parameters = sender.getParameters();
		const encodings = parameters.encodings?.length ? parameters.encodings : [{}];
		parameters.encodings = encodings.map((encoding) => ({...encoding, maxBitrate}));
		await sender.setParameters(parameters);
		logger.info('Битрейт микрофона подстроен под канал', {maxBitrate, ...sample});
	}
}

export const adaptiveAudioBitrate = new AdaptiveAudioBitrate();
