// SPDX-License-Identifier: AGPL-3.0-or-later
// Воркер шифрования зашифрованного звонка KitsuLAN (Ш7д, Р324–Р327) — своя копия воркера шифрования
// LiveKit (`livekit-client/e2ee-worker`): тот же протокол с `E2EEManager`, но кадры шифруются
// пакетами tde2e (`FrameCrypto`, clients/e2e/wasm) с подписью отправителя, а ключи приходят не от
// `KeyProvider`, а из журнала звонка: главный поток (`CallE2EE`) передаёт ключ участника и эпохи.
//
// Открытые байты кадра — по правилам воркера LiveKit (Р327): звук — 1 байт, VP8 — 10 или 3, H264 и
// H265 — по NALU с экранированием RBSP, VP9 — 0. AV1 в зашифрованном звонке выключен: пакет tde2e
// длиннее исходных данных и не ложится в разметку OBU — такой кадр отбрасывается.
//
// Открытого текста воркер не пропускает ни в одну сторону: без ключа кадр не уходит, а кадр, который
// не расшифровался, не показывается. Исключение — кадры, которые вставил сам LiveKit (SIF), как у
// LiveKit.

import {resolveWorkerAssetUrl} from '@app/features/platform/utils/WorkerAssetUrl';
import initE2E, {FrameCrypto} from '@pkgs/kitsulan_e2e/kitsulan_e2e';
import e2eWasmUrl from '@pkgs/kitsulan_e2e/kitsulan_e2e_bg.wasm';
import {UNENCRYPTED_BYTES} from '@pkgs/livekit-client/src/e2ee/constants';
import type {
	E2EEWorkerMessage,
	ErrorMessage,
	InitAck,
	LogMessage,
	PTMetadataFromE2EEMessage,
	ScriptTransformOptions,
} from '@pkgs/livekit-client/src/e2ee/types';
import {isVideoFrame, needsRbspUnescaping, parseRbsp, writeRbsp} from '@pkgs/livekit-client/src/e2ee/utils';
import {isFrameServerInjected} from '@pkgs/livekit-client/src/e2ee/worker/FrameCryptor';
import {processNALUsForEncryption} from '@pkgs/livekit-client/src/e2ee/worker/naluUtils';
import {identifySifPayload} from '@pkgs/livekit-client/src/e2ee/worker/sifPayload';
import {
	appendPacketTrailerToEncodedFrame,
	processPacketTrailer,
} from '@pkgs/livekit-client/src/frameMetadata/frameMetadata';
import type {FrameMetadataPublishOptions} from '@pkgs/livekit-client/src/frameMetadata/types';
import {hasFrameMetadataPublishOptions} from '@pkgs/livekit-client/src/frameMetadata/utils';
import {type VideoCodec, videoCodecs} from '@pkgs/livekit-client/src/room/track/options';
import {mimeTypeToVideoCodecString} from '@pkgs/livekit-client/src/room/track/utils';
import {AsyncQueue} from '@pkgs/livekit-client/src/utils/AsyncQueue';

declare const self: DedicatedWorkerGlobalScope & {onrtctransform?: (event: RTCTransformEvent) => void};

/** Сообщения главного потока (`CallE2EE`) — кроме протокола LiveKit. */
export type CallE2EEWorkerMessage =
	/** Новый звонок: ключ участника на этот звонок. Прежний шифровальщик остаётся для расшифровки. */
	| {readonly kind: 'kitsulanCall'; readonly data: {readonly userId: bigint; readonly privateKey: Uint8Array}}
	/** Новая эпоха журнала (`CallSession.epoch`). */
	| {
			readonly kind: 'kitsulanEpoch';
			readonly data: {
				readonly epoch: number;
				readonly hash: Uint8Array;
				readonly key: Uint8Array;
				readonly participants: Uint8Array;
			};
	  }
	/** Звонок кончился: ключи забыть. */
	| {readonly kind: 'kitsulanEnd'};

type EncodedFrame = RTCEncodedVideoFrame | RTCEncodedAudioFrame;

/** Открытые байты кадра: сколько и нужно ли экранирование RBSP (H264, H265); `null` — не шифровать. */
interface FrameLayout {
	readonly unencryptedBytes: number;
	readonly nalu: boolean;
}

const AUDIO: FrameLayout = {unencryptedBytes: UNENCRYPTED_BYTES.audio, nalu: false};
const VP8_KEY: FrameLayout = {unencryptedBytes: UNENCRYPTED_BYTES.key, nalu: false};
const VP8_DELTA: FrameLayout = {unencryptedBytes: UNENCRYPTED_BYTES.delta, nalu: false};
const WHOLE: FrameLayout = {unencryptedBytes: UNENCRYPTED_BYTES.empty, nalu: false};

/** Номера каналов tde2e — 0…1023: у каждой своей дорожки свой счёт пакетов. */
const MAX_CHANNELS = 1024;
/** Ошибки одного участника — не чаще раза в это время. */
const ERROR_INTERVAL_MS = 10_000;

const queue = new AsyncQueue();
const cryptors: Array<TrackCryptor> = [];
let rtpMap: Map<number, VideoCodec> = new Map();
let sifTrailer: Uint8Array<ArrayBuffer> = new Uint8Array();
let nextChannel = 0;

/** Шифровальщик звонка и прежний — для кадров, что ещё идут со старым ключом после нового звонка. */
let current: FrameCrypto | null = null;
let previous: FrameCrypto | null = null;
const lastErrors = new Map<string, number>();

let ready: Promise<unknown> | null = null;

function loadE2E(): Promise<unknown> {
	ready ??= initE2E({module_or_path: resolveWorkerAssetUrl(e2eWasmUrl)});
	return ready;
}

function log(level: LogMessage['data']['level'], msg: string, context?: Record<string, unknown>): void {
	self.postMessage({kind: 'log', data: {level, msg, context}} satisfies LogMessage);
}

function reportError(participantIdentity: string | undefined, message: string): void {
	const key = participantIdentity ?? '';
	const now = Date.now();
	if (now - (lastErrors.get(key) ?? 0) < ERROR_INTERVAL_MS) return;
	lastErrors.set(key, now);
	self.postMessage({
		kind: 'error',
		data: {error: new Error(message), participantIdentity},
	} satisfies ErrorMessage);
}

/**
 * Участник LiveKit — `user_<человек>_<подключение>` (`Kitsulan.Voice.identity/2`). В журнале звонка
 * участник — подключение (Р369); клиент до Р369 входил человеком (ещё один выпуск).
 */
function participantIdsOf(identity: string | undefined): ReadonlyArray<bigint> {
	const match = identity === undefined ? null : /^user_(\d+)_(\d+)$/.exec(identity);
	return match === null ? [] : [BigInt(match[2]), BigInt(match[1])];
}

function forget(crypto: FrameCrypto | null): void {
	crypto?.free();
}

class TrackCryptor {
	participantIdentity: string | undefined;
	trackId: string;
	private videoCodec: VideoCodec | undefined;
	private hasFrameMetadata = false;
	private frameMetadata: FrameMetadataPublishOptions | undefined;
	private frameMetadataFrameId = 0;
	private channel: number | null = null;
	private transform: symbol | null = null;
	private streams: {readable: ReadableStream; writable: WritableStream; operation: 'encode' | 'decode'} | null =
		null;
	/** Id участника журнала, с которым кадр расшифровался в прошлый раз: подключение или человек. */
	private senderId: bigint | null = null;

	constructor(participantIdentity: string, trackId: string) {
		this.participantIdentity = participantIdentity;
		this.trackId = trackId;
	}

	setVideoCodec(codec: VideoCodec | undefined): void {
		this.videoCodec = codec;
	}

	setHasFrameMetadata(hasFrameMetadata: boolean): void {
		this.hasFrameMetadata = hasFrameMetadata;
	}

	hasActiveTransform(): boolean {
		return this.transform !== null;
	}

	ensureTransform(): boolean {
		if (this.transform !== null) return true;
		if (this.streams === null) return false;
		const {readable, writable, operation} = this.streams;
		return this.setupTransform(operation, readable, writable, this.trackId);
	}

	setupTransform(
		operation: 'encode' | 'decode',
		readable: ReadableStream<EncodedFrame>,
		writable: WritableStream<EncodedFrame>,
		trackId: string,
		codec?: VideoCodec,
		frameMetadata?: FrameMetadataPublishOptions,
	): boolean {
		if (trackId !== this.trackId) this.videoCodec = undefined;
		this.trackId = trackId;
		if (codec) this.videoCodec = codec;
		if (operation === 'encode') {
			this.frameMetadata = frameMetadata;
			this.frameMetadataFrameId = 0;
			if (this.channel === null) {
				this.channel = nextChannel;
				nextChannel = (nextChannel + 1) % MAX_CHANNELS;
			}
		}
		this.streams = {readable, writable, operation};
		const symbol = Symbol('transform');
		const transform = operation === 'encode' ? this.encode : this.decode;
		this.transform = symbol;
		try {
			readable
				.pipeThrough(new TransformStream({transform: transform.bind(this)}))
				.pipeTo(writable)
				.catch((error: unknown) => {
					if (!(error instanceof TypeError && error.message === 'Destination stream closed')) {
						log('warn', 'transform error', {error, trackId});
					}
				})
				.finally(() => {
					if (this.transform === symbol) this.transform = null;
				});
		} catch (error) {
			if (this.transform === symbol) this.transform = null;
			log('error', 'failed to set up transform', {error, trackId});
			return false;
		}
		return true;
	}

	private layout(frame: EncodedFrame): FrameLayout | null {
		if (!isVideoFrame(frame)) return AUDIO;
		const codec = this.detectCodec(frame) ?? this.videoCodec;
		if (codec === 'av1') return null;
		if (codec === 'vp8') return frame.type === 'key' ? VP8_KEY : VP8_DELTA;
		if (codec === 'vp9') return WHOLE;
		try {
			const known = codec === 'h264' || codec === 'h265' ? codec : undefined;
			const nalu = processNALUsForEncryption(new Uint8Array(frame.data), known);
			if (nalu.requiresNALUProcessing) return {unencryptedBytes: nalu.unencryptedBytes, nalu: true};
		} catch {
			// Как у LiveKit: не разобрались в NALU — правила VP8.
		}
		return frame.type === 'key' ? VP8_KEY : VP8_DELTA;
	}

	private detectCodec(frame: RTCEncodedVideoFrame): VideoCodec | undefined {
		const metadata = frame.getMetadata();
		if (metadata.mimeType) {
			const codec = mimeTypeToVideoCodecString(metadata.mimeType);
			if (videoCodecs.includes(codec)) return codec;
		}
		return metadata.payloadType === undefined ? undefined : rtpMap.get(metadata.payloadType);
	}

	private async encode(frame: EncodedFrame, controller: TransformStreamDefaultController): Promise<void> {
		if (frame.data.byteLength === 0) {
			controller.enqueue(frame);
			return;
		}
		// Без ключа кадр не уходит: открытым его не отправить.
		if (current === null || this.channel === null) return;
		const layout = this.layout(frame);
		if (layout === null) {
			reportError(this.participantIdentity, 'AV1 в зашифрованном звонке не поддерживается');
			return;
		}
		const data = new Uint8Array(frame.data);
		const header = Math.min(layout.unencryptedBytes, data.byteLength);
		let out: Uint8Array<ArrayBuffer>;
		try {
			out = current.encrypt(this.channel, data, header) as Uint8Array<ArrayBuffer>;
		} catch (error) {
			// Эпохи ещё нет: звонок только начинается.
			log('debug', 'encrypt failed', {error: String(error), trackId: this.trackId});
			return;
		}
		if (layout.nalu) {
			const body = writeRbsp(out.subarray(header));
			const joined = new Uint8Array(header + body.byteLength);
			joined.set(out.subarray(0, header));
			joined.set(body, header);
			out = joined;
		}
		frame.data = out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength) as ArrayBuffer;
		if (isVideoFrame(frame) && hasFrameMetadataPublishOptions(this.frameMetadata)) {
			if (this.frameMetadata?.frameId) {
				this.frameMetadataFrameId = this.frameMetadataFrameId === 0xffffffff ? 1 : this.frameMetadataFrameId + 1;
			}
			appendPacketTrailerToEncodedFrame(frame, this.frameMetadata, this.frameMetadataFrameId);
		}
		controller.enqueue(frame);
	}

	private async decode(frame: EncodedFrame, controller: TransformStreamDefaultController): Promise<void> {
		if (this.hasFrameMetadata && isVideoFrame(frame)) {
			try {
				const trailer = processPacketTrailer(frame, this.trackId);
				if (trailer.data) frame.data = trailer.data;
				if (trailer.payload) {
					self.postMessage({kind: 'packetTrailerMetadata', data: trailer.payload} satisfies PTMetadataFromE2EEMessage);
				}
			} catch {}
		}
		if (frame.data.byteLength === 0) {
			controller.enqueue(frame);
			return;
		}
		// Кадры, которые вставил сервер LiveKit, — как у LiveKit: только известные.
		if (sifTrailer.byteLength > 0 && isFrameServerInjected(frame.data, sifTrailer)) {
			frame.data = frame.data.slice(0, frame.data.byteLength - sifTrailer.byteLength);
			if (await identifySifPayload(frame.data)) controller.enqueue(frame);
			return;
		}
		const ids = participantIdsOf(this.participantIdentity);
		if (ids.length === 0 || current === null) return;
		const layout = this.layout(frame);
		if (layout === null) return;
		let data = new Uint8Array(frame.data);
		const header = Math.min(layout.unencryptedBytes, data.byteLength);
		if (layout.nalu && needsRbspUnescaping(data.subarray(header))) {
			const body = parseRbsp(data.subarray(header));
			const joined = new Uint8Array(header + body.byteLength);
			joined.set(data.subarray(0, header));
			joined.set(body, header);
			data = joined;
		}
		const plain = this.decrypt(ids, data);
		if (plain === null) {
			reportError(this.participantIdentity, 'кадр участника не расшифровался');
			return;
		}
		frame.data = plain.buffer.slice(plain.byteOffset, plain.byteOffset + plain.byteLength) as ArrayBuffer;
		controller.enqueue(frame);
	}

	/** Расшифровать от участника журнала `ids`: сперва тем id, что подошёл в прошлый раз. */
	private decrypt(ids: ReadonlyArray<bigint>, data: Uint8Array): Uint8Array | null {
		const last = this.senderId;
		const order = last !== null && ids.includes(last) ? [last, ...ids.filter((id) => id !== last)] : ids;
		for (const id of order) {
			const plain = decrypt(id, data);
			if (plain !== null) {
				this.senderId = id;
				return plain;
			}
		}
		return null;
	}
}

/** Расшифровать текущим шифровальщиком, затем прежним; не вышло — `null`. */
function decrypt(userId: bigint, data: Uint8Array): Uint8Array | null {
	for (const crypto of [current, previous]) {
		if (crypto === null) continue;
		try {
			return crypto.decrypt(userId, 0, data);
		} catch {}
	}
	return null;
}

function cryptorFor(participantIdentity: string, trackId: string, previousTrackId?: string): TrackCryptor {
	let cryptor = cryptors.find((c) => c.trackId === trackId);
	if (cryptor === undefined && previousTrackId !== undefined && previousTrackId !== trackId) {
		cryptor = cryptors.find((c) => c.trackId === previousTrackId);
		if (cryptor !== undefined) cryptor.trackId = trackId;
	}
	if (cryptor === undefined) {
		cryptor = new TrackCryptor(participantIdentity, trackId);
		cryptors.push(cryptor);
	} else {
		cryptor.participantIdentity = participantIdentity;
	}
	return cryptor;
}

function removeCryptor(participantIdentity: string, trackId: string): void {
	const index = cryptors.findIndex((c) => c.participantIdentity === participantIdentity && c.trackId === trackId);
	if (index < 0) return;
	const cryptor = cryptors[index];
	cryptor.participantIdentity = undefined;
	if (!cryptor.hasActiveTransform()) cryptors.splice(index, 1);
}

async function handle(message: E2EEWorkerMessage | CallE2EEWorkerMessage): Promise<void> {
	switch (message.kind) {
		case 'init':
			await loadE2E();
			self.postMessage({kind: 'initAck', data: {enabled: false}} satisfies InitAck);
			return;
		case 'enable':
			// Шифрование в зашифрованном звонке не выключается; LiveKit ждёт ответа, чтобы знать состояние.
			self.postMessage(message);
			return;
		case 'decode':
		case 'encode': {
			const {participantIdentity, trackId, codec, hasPacketTrailer, readableStream, writableStream} = message.data;
			const cryptor = cryptorFor(participantIdentity, trackId);
			cryptor.setHasFrameMetadata(hasPacketTrailer);
			cryptor.setupTransform(
				message.kind,
				readableStream,
				writableStream,
				trackId,
				codec,
				message.kind === 'encode' ? message.data.packetTrailer : undefined,
			);
			return;
		}
		case 'removeTransform':
			removeCryptor(message.data.participantIdentity, message.data.trackId);
			return;
		case 'updateCodec': {
			const {participantIdentity, trackId, previousTrackId, codec, hasPacketTrailer} = message.data;
			const cryptor = cryptorFor(participantIdentity, trackId, previousTrackId);
			if (codec) cryptor.setVideoCodec(codec);
			cryptor.setHasFrameMetadata(hasPacketTrailer);
			if (previousTrackId !== undefined) cryptor.ensureTransform();
			return;
		}
		case 'setRTPMap':
			rtpMap = message.data.map;
			return;
		case 'setSifTrailer':
			sifTrailer = message.data.trailer;
			return;
		case 'encryptDataRequest':
		case 'decryptDataRequest':
			// Канал данных в зашифрованном звонке не шифруется (Fluxer включает только `e2ee`).
			self.postMessage({
				kind: 'error',
				data: {error: new Error('шифрование канала данных не поддерживается'), uuid: message.data.uuid},
			} satisfies ErrorMessage);
			return;
		case 'kitsulanCall':
			await loadE2E();
			forget(previous);
			previous = current;
			current = new FrameCrypto(message.data.userId, message.data.privateKey);
			return;
		case 'kitsulanEpoch': {
			const {epoch, hash, key, participants} = message.data;
			try {
				current?.addEpoch(epoch, hash, key, participants);
			} catch (error) {
				log('warn', 'epoch rejected', {epoch, error: String(error)});
			}
			return;
		}
		case 'kitsulanEnd':
			forget(previous);
			forget(current);
			previous = null;
			current = null;
			return;
		default:
			// Ключи LiveKit (`setKey`, `ratchetRequest`) и уровень журнала — не наше: ключи — из журнала звонка.
			return;
	}
}

self.addEventListener('message', (event: MessageEvent<E2EEWorkerMessage | CallE2EEWorkerMessage>) => {
	void queue.run(() =>
		handle(event.data).catch((error: unknown) => log('error', 'worker message failed', {error: String(error)})),
	);
});

// RTCRtpScriptTransform (Safari, Firefox): дорожки приходят событием, а не сообщением.
if ('RTCTransformEvent' in self) {
	self.onrtctransform = (event: RTCTransformEvent) => {
		const transformer = event.transformer;
		const options = transformer.options as ScriptTransformOptions;
		void queue.run(async () => {
			const cryptor = cryptorFor(options.participantIdentity, options.trackId);
			cryptor.setHasFrameMetadata(options.hasPacketTrailer);
			cryptor.setupTransform(
				options.kind,
				transformer.readable,
				transformer.writable,
				options.trackId,
				options.codec,
				options.kind === 'encode' ? options.packetTrailer : undefined,
			);
		});
	};
}
