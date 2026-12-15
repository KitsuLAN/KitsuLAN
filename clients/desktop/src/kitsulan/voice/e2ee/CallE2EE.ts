// SPDX-License-Identifier: AGPL-3.0-or-later
// Зашифрованный звонок в главном потоке (Ш7д, Р324–Р327). Голосовой канал с флагом `e2ee` и звонок в
// личном шифруются по образцу групповых звонков Telegram: ключ участника живёт один звонок, журнал
// звонка (блоки с составом и общим ключом, рассылки сверки) ведут участники, ядро его только
// проверяет и раздаёт (`Kitsulan.Voice.E2E`), а кадры шифрует воркер (`CallE2EEWorker`).
//
// Здесь — журнал и всё, что вокруг него:
//
// - **вход**: перед кадром `UpdateVoiceState` — последний блок журнала (`GetCallChain`) и свой блок
//   «вхожу сам» (нулевой, если журнала нет); ядро пишет его до токена LiveKit. Уже подключённый
//   (перенос модератором, журнал начался заново после перезапуска ядра) входит вызовом
//   `ApplyCallBlock`;
// - **журнал**: блоки и рассылки из `CallChainUpdated`; пропуск по номерам или разрыв шлюза —
//   догонка (`GetCallChain`); блок не лёг — журнал начался заново, войти снова;
// - **уборка**: кого ядро назвало ушедшими (`departed`), убирает любой оставшийся — с небольшой
//   случайной паузой, чтобы не все сразу; опоздавшему ядро ответит «журнал ушёл вперёд»;
// - **сверка**: свои рассылки — ядру (`SendCallBroadcast`); 4 эмодзи — интерфейсу (`emoji`);
// - **воркер**: ключ участника и каждая эпоха журнала;
// - **устройство** (Р368, Р369): участник журнала — голосовое подключение, не человек: у человека
//   их может быть несколько, в одном звонке или в разных. Вход в зашифрованный звонок — в два шага:
//   ядро удерживает номер подключения (`VoiceConnectionReserved`), блок «вхожу сам» — с ним. Блоки и
//   рассылки идут с номером своего подключения. Подключение кончилось (его отключили с другого
//   устройства, «Переключиться на это устройство») — ядро отвечает `VOICE_CONNECTION_REPLACED`,
//   звонок здесь кончается, входа в журнал снова нет. Ядро до Р369 номер не удерживает — тогда
//   участник — человек (ещё один выпуск).

import {Logger} from '@app/features/platform/utils/AppLogger';
import Authentication from '@app/features/auth/state/Authentication';
import {type KitsulanApi, kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {previewPacket} from '@app/kitsulan/voice/e2ee/PreviewCrypto';
import type {CallE2EEWorkerMessage} from '@app/kitsulan/voice/e2ee/CallE2EEWorker';
import {ErrorCode, ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import type {CallChainUpdated} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import initE2E, {CallSession} from '@pkgs/kitsulan_e2e/kitsulan_e2e';
import e2eWasmUrl from '@pkgs/kitsulan_e2e/kitsulan_e2e_bg.wasm';
import {action, makeObservable, observable, observableRef} from 'mobx';

const logger = new Logger('CallE2EE');

/** Звонок: голосовой канал сообщества или личный канал (`guildId` 0). */
interface Place {
	readonly guildId: bigint;
	readonly channelId: bigint;
}

/** Убрать ушедших — после случайной паузы до этого числа мс, чтобы не все оставшиеся сразу. */
const REMOVAL_JITTER_MS = 1_500;
const REMOVAL_MIN_MS = 300;
/** Войти в журнал снова: попыток и пауза между ними (после перезапуска ядро узнаёт подключение не сразу). */
const REJOIN_ATTEMPTS = 20;
const REJOIN_DELAY_MS = 3_000;

let loading: Promise<unknown> | null = null;

// Модуль грузится один раз на вкладку; неудачная загрузка не запоминается.
function loadE2E(): Promise<unknown> {
	loading ??= initE2E({module_or_path: e2eWasmUrl}).catch((error: unknown) => {
		loading = null;
		throw error;
	});
	return loading;
}

function samePlace(a: Place | null, b: Place | null): boolean {
	return a !== null && b !== null && a.guildId === b.guildId && a.channelId === b.channelId;
}

function selfId(): bigint {
	const id = Authentication.currentUserId;
	if (id === null) throw new Error('нет текущего пользователя');
	return BigInt(id);
}

function sleep(ms: number): Promise<void> {
	return new Promise((resolve) => setTimeout(resolve, ms));
}

/** Звонок идёт на другом устройстве того же человека (Р368). */
function replaced(error: unknown): boolean {
	return kitsulanError(error)?.reason === ErrorReason.VOICE_CONNECTION_REPLACED;
}

/** Воркер шифрования звонка — своя копия воркера LiveKit (`CallE2EEWorker`). */
export function createCallE2EEWorker(): Worker {
	const worker = new Worker(new URL('./CallE2EEWorker.ts', import.meta.url), {
		type: 'module',
		name: 'kitsulan-call-e2ee-worker',
	});
	CallE2EE.attachWorker(worker);
	return worker;
}

/**
 * Значение `e2ee_key` для Fluxer в `VOICE_SERVER_UPDATE` зашифрованного звонка: по нему Fluxer
 * подключает комнату с воркером шифрования. Это не ключ — ключи приходят в воркер из журнала звонка,
 * а `setKey` LiveKit воркер не слушает.
 */
export const CALL_E2EE_MARKER = 'kitsulan-call-e2ee';

class CallE2EEStore {
	/** Идёт зашифрованный звонок и журнал начат. */
	encrypted = false;
	previewScope = '';

	previewConnection(place: Place): bigint {
		return this.previewScope && samePlace(this.place, place) ? this.connectionId : 0n;
	}

	async preview(place: Place, sender: bigint, data: Uint8Array, epoch?: bigint) {
		const session = this.session;
		const scope = this.previewScope;
		const id = this.previewConnection(place);
		if (!id || !session?.active || session.userId !== id || !session.participants().includes(sender)) return null;
		const height = BigInt(session.height);
		if (epoch === undefined ? sender !== id : epoch !== height || sender === id) return null;
		const key = [place.guildId, place.channelId, sender].join(':');
		const image = await previewPacket(session, key, sender, data, epoch === undefined);
		if (this.session !== session || this.previewScope !== scope || !session.active || BigInt(session.height) !== height) return null;
		return {image, epoch: height};
	}
	/** Четыре эмодзи сверки последнего блока; `null` — сверка ещё идёт. */
	emoji: ReadonlyArray<string> | null = null;
	/** Сколько участников в журнале. */
	participants = 0;

	private api: KitsulanApi | null = null;
	private place: Place | null = null;
	/** Голосовое подключение этого устройства (`VoiceServerUpdated`): им подписаны записи в журнал (Р368). */
	private connectionId = 0n;
	/** Ядро до Р369: участник журнала — человек, а не подключение. */
	private legacy = false;
	private session: CallSession | null = null;
	/** Вход, отправленный ядру кадром `UpdateVoiceState`: ждёт `VoiceServerUpdated`. */
	private pending: {place: Place; session: CallSession; block: Uint8Array} | null = null;
	/** Номер следующей рассылки сверки; `null` — ещё не знаем. */
	private nextBroadcast: bigint | null = null;
	private worker: Worker | null = null;
	/** Ушедшие по последнему слову ядра и таймер их уборки. */
	private departed: ReadonlyArray<bigint> = [];
	private removalTimer: ReturnType<typeof setTimeout> | null = null;
	/** Растёт с каждым звонком: ответы прежнего звонка отбрасываются. */
	private generation = 0;
	private catchingUp = false;

	constructor() {
		makeObservable<CallE2EEStore, 'publish'>(this, {
			encrypted: observable,
			previewScope: observable,
			emoji: observableRef,
			participants: observable,
			publish: action,
		});
	}

	/** Человек в зашифрованном звонке (журнал может ещё начинаться): AV1 в нём выключен (Р327). */
	get inCall(): boolean {
		return this.place !== null || this.pending !== null;
	}

	/** Команды инстанса (их даёт сокет шлюза). */
	bind(api: KitsulanApi): void {
		this.api = api;
	}

	/**
	 * Вход в звонок подключением `connectionId` (`null` — человеком, ядро до Р369): блок журнала для
	 * кадра `UpdateVoiceState`; пусто — звонок не шифруется. Ошибка команды — кадр уходит без блока,
	 * отказ скажет ядро.
	 */
	async prepareEntry(guildId: bigint, channelId: bigint, connectionId: bigint | null): Promise<Uint8Array> {
		const api = this.api;
		if (api === null) return new Uint8Array();
		await loadE2E();
		const chain = await api.voice.getCallChain({call: {guildId, channelId}, fromHeight: -1n, fromBroadcast: -1n});
		this.pending?.session.free();
		this.pending = null;
		if (!chain.e2ee) return new Uint8Array();
		this.legacy = connectionId === null;
		const session = new CallSession(connectionId ?? selfId());
		const block = session.joinBlock(chain.blocks.at(-1) ?? null);
		this.pending = {place: {guildId, channelId}, session, block};
		return block;
	}

	/** Ядро приняло вход или перенесло в другой канал (`VoiceServerUpdated`). */
	onVoiceServer(guildId: bigint, channelId: bigint, connectionId: bigint, e2ee: boolean): void {
		const place = {guildId, channelId};
		if (!e2ee) {
			this.end();
			return;
		}
		const pending = this.pending;
		if (pending !== null && samePlace(pending.place, place)) {
			this.pending = null;
			try {
				pending.session.start(pending.block);
			} catch (error) {
				logger.error('не начать звонок со своего блока', error);
				pending.session.free();
				this.end();
				return;
			}
			this.begin(place, connectionId, pending.session);
			return;
		}
		// Тот же звонок на другом узле (Р341).
		if (this.session !== null && samePlace(this.place, place)) {
			this.connectionId = connectionId;
			return;
		}
		// Перенос модератором в зашифрованный звонок: блока в журнале ещё нет.
		this.end();
		this.place = place;
		this.connectionId = connectionId;
		void this.rejoin(this.generation);
	}

	/** Ядро не пустило (`VoiceRejected`): подготовленный блок не понадобится, идущий звонок — как был. */
	onRejected(): void {
		this.pending?.session.free();
		this.pending = null;
	}

	/** Человек вышел из голоса. */
	onLeft(): void {
		this.pending?.session.free();
		this.pending = null;
		this.end();
	}

	/** Сокет шлюза снова на связи: догнать журнал (ядро могло перезапуститься). */
	onReconnected(): void {
		if (this.place !== null) void this.catchUp();
	}

	/** Воркер шифрования комнаты (`createCallE2EEWorker`). */
	attachWorker(worker: Worker): void {
		this.worker = worker;
		if (this.session?.active) {
			this.post({kind: 'kitsulanCall', data: {userId: this.session.userId, privateKey: this.session.privateKey()}});
			this.postEpoch();
		}
	}

	/** Журнал изменился (`CallChainUpdated`). */
	onChainUpdated(update: CallChainUpdated): void {
		const place = {guildId: update.guildId, channelId: update.channelId};
		if (!samePlace(this.place, place) || this.session === null) return;
		this.consume(update.blocks, update.height, update.broadcasts, update.broadcastOffset, update.departed);
	}

	// --- Журнал ---

	private begin(place: Place, connectionId: bigint, session: CallSession): void {
		this.session?.free();
		this.place = place;
		this.connectionId = connectionId;
		this.session = session;
		this.nextBroadcast = null;
		this.post({kind: 'kitsulanCall', data: {userId: session.userId, privateKey: session.privateKey()}});
		this.postEpoch();
		this.publish();
		this.sendOutbound();
	}

	private end(): void {
		this.generation += 1;
		this.session?.free();
		this.session = null;
		this.place = null;
		this.connectionId = 0n;
		this.nextBroadcast = null;
		this.departed = [];
		if (this.removalTimer !== null) clearTimeout(this.removalTimer);
		this.removalTimer = null;
		this.post({kind: 'kitsulanEnd'});
		this.publish();
	}

	/** Блоки с высоты `height` и рассылки с номера `offset`; `false` — журнал не сходится. */
	private consume(
		blocks: ReadonlyArray<Uint8Array>,
		height: bigint,
		broadcasts: ReadonlyArray<Uint8Array>,
		offset: bigint,
		departed: ReadonlyArray<bigint>,
	): boolean {
		const session = this.session;
		if (session === null) return false;
		if (blocks.length > 0) {
			if (height > BigInt(session.height) + 1n) {
				void this.catchUp();
				return false;
			}
			for (const [index, block] of blocks.entries()) {
				if (height + BigInt(index) <= BigInt(session.height)) continue;
				try {
					session.applyBlock(block);
				} catch (error) {
					logger.warn('блок журнала не лёг — журнал начался заново', error);
					void this.restart();
					return false;
				}
				// Новая эпоха — воркеру сразу: прежнюю он забудет через 10 с.
				this.postEpoch();
				this.nextBroadcast = null;
			}
		}
		if (broadcasts.length > 0) {
			if (this.nextBroadcast !== null && offset > this.nextBroadcast) {
				void this.catchUp();
				return false;
			}
			for (const [index, message] of broadcasts.entries()) {
				const number = offset + BigInt(index);
				if (this.nextBroadcast !== null && number < this.nextBroadcast) continue;
				try {
					session.receiveBroadcast(message);
				} catch (error) {
					// Рассылка прошлого блока или чужая ошибка — звонок от неё не ломается.
					logger.debug('рассылка сверки не принята', error);
				}
			}
			this.nextBroadcast = offset + BigInt(broadcasts.length);
		}
		this.departed = departed;
		this.scheduleRemoval();
		this.publish();
		this.sendOutbound();
		return true;
	}

	/** Догнать журнал после пропуска или разрыва. */
	private async catchUp(): Promise<void> {
		const api = this.api;
		const place = this.place;
		const session = this.session;
		if (api === null || place === null || this.catchingUp) return;
		if (session === null) {
			await this.rejoin(this.generation);
			return;
		}
		this.catchingUp = true;
		const generation = this.generation;
		try {
			const chain = await api.voice.getCallChain({
				call: place,
				fromHeight: BigInt(session.height) + 1n,
				fromBroadcast: this.nextBroadcast ?? 0n,
			});
			if (generation !== this.generation) return;
			if (!chain.e2ee) {
				this.end();
				return;
			}
			// Журнал короче нашего или его нет — ядро начало его заново.
			if (chain.lastHeight < BigInt(session.height)) {
				await this.restart();
				return;
			}
			// Отставание больше, чем ядро держит блоков, — войти заново.
			if (chain.blocks.length > 0 && chain.height > BigInt(session.height) + 1n) {
				await this.restart();
				return;
			}
			this.nextBroadcast = null;
			this.consume(chain.blocks, chain.height, chain.broadcasts, chain.broadcastOffset, chain.departed);
		} catch (error) {
			logger.warn('журнал звонка не догнан', error);
		} finally {
			this.catchingUp = false;
		}
	}

	/** Журнал начался заново: прежний звонок ещё расшифровывает в воркере, пока входим снова. */
	private async restart(): Promise<void> {
		this.generation += 1;
		this.session?.free();
		this.session = null;
		this.publish();
		await this.rejoin(this.generation);
	}

	/**
	 * Войти в журнал уже подключённым (`ApplyCallBlock`): после переноса или нового журнала. Только со
	 * своим подключением: без него устройство не в звонке.
	 */
	private async rejoin(generation: number): Promise<void> {
		const api = this.api;
		const place = this.place;
		const connectionId = this.connectionId;
		if (api === null || place === null || connectionId === 0n) return;
		await loadE2E();
		for (let attempt = 0; attempt < REJOIN_ATTEMPTS; attempt += 1) {
			if (generation !== this.generation) return;
			const session = new CallSession(this.legacy ? selfId() : connectionId);
			try {
				const chain = await api.voice.getCallChain({call: place, fromHeight: -1n, fromBroadcast: -1n});
				if (!chain.e2ee || generation !== this.generation) {
					session.free();
					return;
				}
				const block = session.joinBlock(chain.blocks.at(-1) ?? null);
				await api.voice.applyCallBlock({call: place, block, connectionId});
				if (generation !== this.generation) {
					session.free();
					return;
				}
				session.start(block);
				this.begin(place, connectionId, session);
				return;
			} catch (error) {
				session.free();
				if (replaced(error)) {
					if (generation === this.generation) this.onReplaced();
					return;
				}
				const code = kitsulanError(error)?.code;
				// Журнал ушёл вперёд — сразу снова; ядро ещё не знает подключение — подождать.
				if (code === ErrorCode.CONFLICT) continue;
				logger.warn('не войти в журнал звонка', error);
				await sleep(REJOIN_DELAY_MS);
			}
		}
	}

	private scheduleRemoval(): void {
		if (this.departed.length === 0) {
			if (this.removalTimer !== null) clearTimeout(this.removalTimer);
			this.removalTimer = null;
			return;
		}
		if (this.removalTimer !== null) return;
		const delay = REMOVAL_MIN_MS + Math.floor(Math.random() * REMOVAL_JITTER_MS);
		const generation = this.generation;
		this.removalTimer = setTimeout(() => {
			this.removalTimer = null;
			if (generation === this.generation) void this.removeDeparted();
		}, delay);
	}

	/** Убрать ушедших с новым общим ключом. Успел другой — ядро скажет «журнал ушёл вперёд». */
	private async removeDeparted(): Promise<void> {
		const api = this.api;
		const place = this.place;
		const session = this.session;
		if (api === null || place === null || session === null || !session.active) return;
		const inChain = new Set(session.participants());
		const gone = this.departed.filter((id) => inChain.has(id));
		if (gone.length === 0) return;
		const generation = this.generation;
		try {
			const block = session.removeBlock(BigInt64Array.from(gone));
			await api.voice.applyCallBlock({call: place, block, connectionId: this.connectionId});
		} catch (error) {
			if (replaced(error)) {
				if (generation === this.generation) this.onReplaced();
				return;
			}
			if (kitsulanError(error)?.code !== ErrorCode.CONFLICT) logger.warn('ушедших не убрать', error);
		}
	}

	/** Подключение этого устройства кончилось (Р368, Р369): звонок здесь кончился, входа снова нет. */
	private onReplaced(): void {
		logger.info('подключение этого устройства кончилось — журнал здесь закрыт');
		this.end();
	}

	/** Свои рассылки сверки — ядру, по порядку. */
	private sendOutbound(): void {
		const api = this.api;
		const place = this.place;
		const session = this.session;
		if (api === null || place === null || session === null || !session.active) return;
		const connectionId = this.connectionId;
		const generation = this.generation;
		let messages: Array<Uint8Array>;
		try {
			messages = session.pullOutbound() as Array<Uint8Array>;
		} catch {
			return;
		}
		void messages.reduce<Promise<unknown>>(
			(previous, broadcast) =>
				previous.then(() => {
					// Звонок кончился или журнал начался заново — рассылки прежнего ключа никому не нужны.
					if (generation !== this.generation) return;
					return api.voice.sendCallBroadcast({call: place, broadcast, connectionId}).catch((error: unknown) => {
						if (!replaced(error)) logger.warn('рассылка сверки не ушла', error);
						else if (generation === this.generation) this.onReplaced();
					});
				}),
			Promise.resolve(),
		);
	}

	private postEpoch(): void {
		const session = this.session;
		if (session === null || !session.active) return;
		const epoch = session.epoch();
		try {
			this.post({
				kind: 'kitsulanEpoch',
				data: {epoch: epoch.epoch, hash: epoch.hash, key: epoch.key, participants: epoch.participants},
			});
		} finally {
			epoch.free();
		}
	}

	private post(message: CallE2EEWorkerMessage): void {
		this.worker?.postMessage(message);
	}

	private publish(): void {
		const session = this.session;
		this.encrypted = session !== null && session.active;
		this.previewScope = session?.active ? [this.generation, this.connectionId, session.height].join(':') : '';
		this.emoji = this.encrypted ? ((session?.emoji() as Array<string> | undefined) ?? null) : null;
		this.participants = this.encrypted && session !== null ? session.participants().length : 0;
	}
}

export const CallE2EE = new CallE2EEStore();
