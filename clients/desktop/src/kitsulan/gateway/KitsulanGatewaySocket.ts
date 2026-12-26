// SPDX-License-Identifier: AGPL-3.0-or-later

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {
	type GatewayDispatchDelivery,
	type GatewayDispatchReceipt,
	type GatewayHandoffSeed,
	type GatewayResumeSeed,
	type GatewaySocket,
	type GatewaySocketEvents,
	GatewayState,
	type GatewayVoiceSignalParams,
	type GatewayVoiceStateUpdateParams,
	VoiceSignalSendResult,
} from '@app/features/gateway/transport/GatewaySocket';
import type {GatewayGuildSubscriptions} from '@app/features/gateway/transport/GatewaySubscriptionLedger';
import {ATTACHMENT_URL_REFRESH_MARGIN_MS} from '@app/features/messaging/utils/AttachmentCdnUrl';
import {Logger} from '@app/features/platform/utils/AppLogger';
import type {GatewayCustomStatusPayload} from '@app/features/user/state/CustomStatus';
import {parseStreamKey} from '@app/features/voice/components/StreamKeys';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {showNewLogin} from '@app/kitsulan/auth/NewLoginNotice';
import {DeferredEmits} from '@app/kitsulan/gateway/DeferredEmits';
import {type CoreEvent, createGatewayCore, type GatewayCore} from '@app/kitsulan/gateway/GatewayCoreModule';
import {gatewayFocus} from '@app/kitsulan/gateway/GatewayFocus';
import {type TrafficRow, trafficRows} from '@app/kitsulan/gateway/GatewayTraffic';
import {applyChannelHeads, knownChannelMessages, replaceWithLatestPage} from '@app/kitsulan/gateway/MessageWindow';
import {SessionMirror} from '@app/kitsulan/gateway/SessionMirror';
import {accountSettings} from '@app/kitsulan/gateway/translate/AccountSettings';
import {channelChanges, latestPage} from '@app/kitsulan/gateway/translate/Changes';
import {type Dispatch, dispatch, type TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import {translateEvent} from '@app/kitsulan/gateway/translate/Events';
import {hasFiles, messageFileHashes} from '@app/kitsulan/gateway/translate/Message';
import {CallTranslator} from '@app/kitsulan/gateway/translate/Calls';
import {refreshInstanceAfterReconnect} from '@app/kitsulan/traffic/InstanceRefresh';
import {CallE2EE} from '@app/kitsulan/voice/e2ee/CallE2EE';
import {readyPayload, sessionIdOf} from '@app/kitsulan/gateway/translate/Synced';
import {guildSettings} from '@app/kitsulan/gateway/translate/Settings';
import {presenceStatus} from '@app/kitsulan/gateway/translate/User';
import {deviceLocale, id, snowflake} from '@app/kitsulan/rest/Convert';
import {type MutationKind, mutationField} from '@app/kitsulan/rest/Mutations';
import type {BridgeGateway} from '@app/kitsulan/rest/RestBridge';
import HomeStore from '@app/kitsulan/home/HomeStore';
import {instanceFilesUrl} from '@app/kitsulan/instance/InstanceFiles';
import {currentVoiceNodes} from '@app/kitsulan/instance/InstanceVoice';
import {type NodeLatency, nodeLatencies} from '@app/kitsulan/voice/NodeLatency';
import GuildHeirs from '@app/kitsulan/guild/GuildHeirs';
import MemberRoster from '@app/kitsulan/guild/MemberRoster';
import LobbyStore from '@app/kitsulan/lobby/LobbyStore';
import ClientUpdate from '@app/kitsulan/update/ClientUpdate';
import ProfileImages from '@app/kitsulan/files/ProfileImages';
import {create, fromBinary, type MessageInitShape, toBinary} from '@bufbuild/protobuf';
import {Code, ConnectError} from '@connectrpc/connect';
import {GatewayCloseCodes, type GatewayErrorCode, GatewayErrorCodes} from '@fluxer/constants/src/GatewayConstants';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {type AttachmentTicket, AttachmentTickets} from '@kitsulan/files/src/AttachmentTickets';
import {addressPass} from '@kitsulan/files/src/NodeKey';
import {bytesOfHex} from '@app/kitsulan/rest/Convert';
import type {DirectChannel} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import type {Thread} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';
import {
	ClientFrameSchema,
	type Event,
	EventSchema,
	type MutationResult,
	PresenceStatus,
	type ServerFrame,
	type Synced,
	ServerFrameSchema,
	VoiceRejectReason,
} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {
	type ChannelState,
	type GetChannelChangesResponse,
	GetChannelChangesResponseSchema,
	type Message,
} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import type {NotificationSettings, UserSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import EventEmitter from 'eventemitter3';
import {compareStructural, reaction} from 'mobx';

export interface KitsulanGatewaySocketOptions {
	readonly gatewayUrl: string;
	/** Адрес инстанса без `/rpc`. */
	readonly rpcBaseUrl: string;
	readonly token: string;
	/** Статус Fluxer, с которым появиться; null — выбранный в настройках аккаунта: его знает ядро. */
	readonly status: string | null;
	/** Показан ли восстановленный из снимка экран (`Initialization.isStale`). */
	readonly showsRestoredView: () => boolean;
	readonly logName?: string;
}

type ClientFrameKind = MessageInitShape<typeof ClientFrameSchema>['kind'];

/** Пауза перед новой сессией после сбоя перевода или обработки: растёт, пока сбои идут подряд. */
const restartDelayMs = (failures: number): number => Math.min(60_000, 1_000 * 2 ** Math.max(0, failures - 1));
const CORE_LOAD_RETRY_MS = 3_000;
/** Сколько участников по id ядро отдаёт за один `RequestMembers`. */
const MEMBERS_BY_ID_LIMIT = 100;
/** Сколько диапазонов строк списка участников ядро принимает в одной подписке. */
const MEMBER_LIST_RANGES = 3;
/** Протокол построчных изменений списка Fluxer (`member_list_ops`), который ядро понимает (Р372). */
const MEMBER_LIST_ROW_OPS = 1;
/** Догонка встаёт в очередь по расписанию событий сообщений: не срочно, пачкой. */
const CATCH_UP_SCHEDULE = 'MESSAGE_UPDATE';
/** Дольше событие билета не ждёт: адреса без него Fluxer продлит сам. */
const TICKET_WAIT_MS = 3_000;

/** Событие ядра, разобранное один раз: кадр и догонка — уже сообщениями Protobuf. */
type DecodedCoreEvent =
	| Exclude<CoreEvent, {type: 'frame'} | {type: 'changes'}>
	| {readonly type: 'frame'; readonly frame: ServerFrame; readonly byteSize: number}
	| {
			readonly type: 'changes';
			readonly guildId: bigint;
			readonly channelId: bigint;
			readonly response: GetChannelChangesResponse;
			readonly byteSize: number;
	  };

function decodeCoreEvent(event: CoreEvent): DecodedCoreEvent {
	switch (event.type) {
		case 'frame':
			return {type: 'frame', frame: fromBinary(ServerFrameSchema, event.bytes), byteSize: event.bytes.byteLength};
		case 'changes':
			return {
				type: 'changes',
				guildId: event.guildId,
				channelId: event.channelId,
				response: fromBinary(GetChannelChangesResponseSchema, event.bytes),
				byteSize: event.bytes.byteLength,
			};
		default:
			return event;
	}
}

/** Сообщения события с файлами Kitsunebi: вложениями или картинками превью. */
function messagesWithAttachments(event: DecodedCoreEvent): Array<Message> {
	const messages: Array<Message> = [];
	if (event.type === 'frame' && event.frame.kind.case === 'event') {
		const kind = event.frame.kind.value.kind;
		if ((kind.case === 'messageCreated' || kind.case === 'messageUpdated') && kind.value.message) {
			messages.push(kind.value.message);
		}
	} else if (event.type === 'changes') {
		const result = event.response.result;
		if (result.case === 'tooLong') messages.push(...result.value.messages);
		if (result.case === 'changes') {
			for (const change of result.value.changes) {
				if (change.kind.case === 'upserted') messages.push(change.kind.value);
			}
		}
	}
	return messages.filter(hasFiles);
}

/** Билет ядра для адресов: паспорт — сразу на ключ узла (Р366). */
const ticketOf = async (response: {
	blobUrl: string;
	passport: string;
	expiresAtMs: bigint;
}): Promise<AttachmentTicket> => ({
	blobUrl: response.blobUrl,
	pass: await addressPass(response.blobUrl, response.passport),
	expiresAtMs: Number(response.expiresAtMs),
});

/** Шлюз KitsuLAN за сокетом Fluxer; другого сокета у учётной записи не бывает. */
export function kitsulanGateway(socket: GatewaySocket | null): BridgeGateway | null {
	return socket instanceof KitsulanGatewaySocket ? socket : null;
}

/**
 * Сокет шлюза для Fluxer поверх ядра клиента KitsuLAN (шаг 5.2b). Пульс, Resume, паузы
 * переподключения, `seq` и `pts` — забота ядра; здесь — перевод кадров Protobuf в события
 * Fluxer и его вызовов в кадры ядра. Снаружи — та же поверхность, что у `GatewaySocket` Fluxer.
 */
/** Отказ ядра войти в голос (Ш7) → ошибка шлюза Fluxer: её понимает голосовой движок. */
const VOICE_REJECTS: Partial<Record<VoiceRejectReason, GatewayErrorCode>> = {
	[VoiceRejectReason.PERMISSION_DENIED]: GatewayErrorCodes.VOICE_PERMISSION_DENIED,
	[VoiceRejectReason.CHANNEL_FULL]: GatewayErrorCodes.VOICE_CHANNEL_FULL,
	// Предел подключений к голосу на инстансе (Р261): своего кода у Fluxer нет — «мест нет, позже».
	[VoiceRejectReason.INSTANCE_FULL]: GatewayErrorCodes.VOICE_CHANNEL_FULL,
	// Подключений одного человека в канале — предел канала (Р369).
	[VoiceRejectReason.CONNECTION_LIMIT]: GatewayErrorCodes.VOICE_CONNECTION_LIMIT_REACHED,
	[VoiceRejectReason.UNAVAILABLE]: GatewayErrorCodes.VOICE_TOKEN_FAILED,
	// Зашифрованный звонок (Ш7д): блока журнала нет или он неверный.
	[VoiceRejectReason.E2E_REQUIRED]: GatewayErrorCodes.VOICE_E2EE_REQUIRED,
};

/** Сколько раз войти снова, когда журнал звонка ушёл вперёд, пока готовился блок (Ш7д). */
const E2E_STALE_RETRIES = 3;

/** Вход этого устройства в голос, пока он не принят. */
interface VoiceEntry {
	params: GatewayVoiceStateUpdateParams;
	/** Сколько раз вход повторён после «журнал ушёл вперёд». */
	retries: number;
	/** Номер подключения, который ядро удержало для входа в зашифрованный звонок (Р369). */
	reserved: bigint | null;
	/** Ядро до Р369 номер не удерживает: вход одним кадром, участник журнала — человек. */
	legacy: boolean;
	/** Задержки до голосовых узлов, намеренные при входе (Р341): и для второго шага. */
	latencies: ReadonlyArray<NodeLatency>;
}

/**
 * Плановый обрыв (`Reconnect`: копию ядра останавливают или обновляют, Р343): столько Fluxer не знает об
 * обрыве — переподключение и старт одиночного ядра укладываются, плашка «нет связи» не мелькает (Р354).
 * Не успели — обрыв как обычный: плашка через паузу самого Fluxer.
 */
const PLANNED_RECONNECT_GRACE_MS = 20_000;

export class KitsulanGatewaySocket
	extends EventEmitter<GatewaySocketEvents>
	implements GatewaySocket, BridgeGateway
{
	private readonly log: Logger;
	/**
	 * Билеты на вложения (Ш6а): меняются раньше, чем Fluxer начнёт продлевать адреса с ними; берёт их
	 * и мост, и сам сокет — до событий с вложениями.
	 */
	readonly attachmentTickets = new AttachmentTickets(
		() => instanceFilesUrl(this.options.rpcBaseUrl),
		ATTACHMENT_URL_REFRESH_MARGIN_MS,
		async (_guildId, channelId, hex, messageId) => ticketOf(await this.rpc().message.getAttachmentTicket({channelId, blake3: bytesOfHex(hex), messageId})),
		Date.now,
		(channelId) => this.translateContext().directGroup(channelId) !== undefined,
	);
	private api: KitsulanApi | null = null;
	/**
	 * События ядра, которые ждут билетов на вложения своих сообщений: адреса придут к Fluxer сразу с
	 * билетом. За первым ждущим ждут и следующие — порядок не меняется.
	 */
	private readonly held: Array<() => void> = [];
	private ticketsAwaited = 0;
	private holdTimer: number | null = null;
	private readonly mirror = new SessionMirror(this.attachmentTickets);
	private readonly emits: DeferredEmits;
	private core: GatewayCore | null = null;
	/** Снять слежение за фокусом (Р367): оно у каждого ядра своё. */
	private unwatchFocus: (() => void) | null = null;
	/** Мутации интерфейса без ответа сервера: id ядра → промис моста (Ш5.3г). */
	private readonly mutations = new Map<
		bigint,
		{resolve: (result: MutationResult) => void; reject: (error: unknown) => void}
	>();
	/** Растёт с каждым ядром: события остановленного ядра и запоздалая загрузка отбрасываются. */
	private coreGeneration = 0;
	private coreStarting = false;
	private restartTimer: number | null = null;
	/** Плановый обрыв (Р354): пока таймер идёт, Fluxer считает соединение живым. */
	private plannedReconnectTimer: number | null = null;
	private state: GatewayState = GatewayState.Disconnected;
	private sessionId: string | null = null;
	private token: string;
	private status: PresenceStatus;
	private dispatchGeneration = 0;
	private dispatchSequence = 0;
	private readonly completedReceipts = new WeakSet<GatewayDispatchReceipt>();
	private consecutiveFailures = 0;
	/** На список какого канала гильдии подписано ядро: у ядра подписка одна на гильдию (Р76). */
	private readonly memberLists = new Map<string, string>();
	/** Подписка ядра на ветки по гильдиям (Р360): Fluxer шлёт её частями, ядру — целиком. */
	private readonly threadSubs = new Map<string, {active: boolean; lists: ReadonlyArray<string>}>();
	/** Гильдия последнего входа в голос — для выхода без гильдии. */
	private voiceGuildId: string | null = null;
	/** Канал, куда ушёл последний вход: кадр с другим каналом — снова вход, ему нужен блок журнала (Ш7д). */
	private voiceChannelId: string | null = null;
	/** Кадры голоса — строго по порядку: вход ждёт блок журнала звонка (Ш7д). */
	private voiceQueue: Promise<void> = Promise.resolve();
	/** Вход этого устройства, пока ядро его не приняло или не отказало. */
	private voiceEntry: VoiceEntry | null = null;
	/**
	 * Голосовое подключение этого устройства (Р369): у человека их может быть несколько, кадры Fluxer с
	 * номером другого своего устройства (флаги, «Отключить устройство») и токены для него — не о нём.
	 */
	private voiceConnectionId: string | null = null;
	/** Звонки в личных каналах (Р283): какие уже сказаны Fluxer. */
	private readonly calls = new CallTranslator();

	constructor(private readonly options: KitsulanGatewaySocketOptions) {
		super();
		this.log = new Logger(options.logName ?? 'Gateway');
		this.token = options.token;
		this.status = options.status === null ? PresenceStatus.UNSPECIFIED : presenceStatus(options.status);
		this.emits = new DeferredEmits({
			showsRestoredView: options.showsRestoredView,
			overflow: () => this.restartSession('очередь событий переполнилась до показа экрана'),
			error: (message, error) => this.log.error(message, error),
		});
	}

	// --- Соединение ---

	connect(): void {
		if (this.core !== null || this.coreStarting) {
			this.core?.wake(false);
			return;
		}
		this.cancelCoreStart();
		this.setState(GatewayState.Connecting);
		this.startCore();
	}

	/**
	 * Без `resumable` — выйти. С ним Fluxer просит оборвать соединение и продолжить сессию: ядро
	 * держит соединение само, ему достаточно проверить его (`wake`).
	 */
	disconnect(code = 1000, reason = 'Client disconnecting', resumable = false): void {
		this.log.info(`Disconnect requested: [${code}] ${reason}, resumable=${resumable}`);
		if (resumable) {
			this.core?.wake(true);
			return;
		}
		this.stopCore();
		this.setState(GatewayState.Disconnected);
	}

	simulateNetworkDisconnect(): void {
		// Оборвать соединение снаружи ядро не даёт; ближе всего — проверка соединения.
		this.log.warn('Simulated network disconnect is not supported by the client core; probing instead');
		this.core?.wake(true);
	}

	reset(shouldReconnect = true): void {
		this.log.info(`Resetting gateway connection (reconnect=${shouldReconnect})`);
		this.emits.discard();
		this.stopCore();
		this.clearSession();
		this.consecutiveFailures = 0;
		this.setState(GatewayState.Disconnected);
		if (shouldReconnect) this.connect();
	}

	handleNetworkStatusChange(online: boolean): void {
		this.emits.push(0, null, () => this.emit('networkStatusChange', online));
		if (online) this.core?.wake(true);
	}

	/** Приложение вернулось на экран: в пассивном режиме ядро проверяет соединение без запасного сокета. */
	probeAfterResume(_reason: string, _options?: {accelerateReconnect?: boolean}): void {
		this.core?.wake(false);
	}

	forceReconnectFromResume(reason: string): void {
		// Ядро само опознаёт мёртвое соединение по пульсу после `wake`; Fluxer считает его мёртвым —
		// как при смене сети, с запасным сокетом (Р141).
		this.log.debug(`Force reconnect requested: ${reason}`);
		this.core?.wake(true);
	}

	/** Токен для следующего ядра: у запущенного он свой с рождения. */
	setToken(token: string): void {
		this.token = token;
	}

	/** Продолжение сессии ядро держит у себя; чужой номер Fluxer ему не подходит. */
	seedResume(_seed: GatewayResumeSeed): void {}

	/** Передать сессию фоновому движку Fluxer нельзя: ядро её не отдаёт, фон начнёт свою. */
	closeForHandoff(code: number, reason: string): GatewayHandoffSeed | null {
		this.log.info(`Closing for handoff: [${code}] ${reason}`);
		this.stopCore();
		this.setState(GatewayState.Disconnected);
		this.emits.flush();
		return null;
	}

	getState(): GatewayState {
		return this.state;
	}

	getSessionId(): string | null {
		return this.sessionId;
	}

	isConnected(): boolean {
		return this.state === GatewayState.Connected;
	}

	// --- Для моста REST (`BridgeGateway`) ---

	guildOf(channelId: bigint): bigint | undefined {
		return this.mirror.guildOf(channelId);
	}

	threadObserved(thread: Thread): void {
		this.mirror.observeThread(thread);
	}

	translateContext(): TranslateContext {
		return this.mirror.context(Date.now(), deviceLocale());
	}

	/** Ядро ведёт канал от `pts` истории: события новее — применять, пропуск — догонять (Р65). */
	historyLoaded(guildId: bigint, channelId: bigint, pts: bigint): void {
		this.core?.historyLoaded(guildId, channelId, pts);
	}

	outgoingNonce(fluxerNonce: string | undefined): bigint {
		return this.mirror.outgoingNonce(fluxerNonce);
	}

	startTyping(guildId: bigint, channelId: bigint): void {
		this.send({case: 'startTyping', value: {guildId, channelId}});
	}

	ackRead(channelId: bigint, messageId: bigint): void {
		this.core?.ackRead(channelId, messageId);
	}

	/** Трафик шлюза по видам кадров с создания ядра сессии (Р367); без ядра — пусто. */
	traffic(): Array<TrafficRow> {
		return this.core === null ? [] : trafficRows(this.core.traffic());
	}

	mutate(kind: MutationKind, payload: Uint8Array): Promise<MutationResult> {
		const core = this.core;
		if (core === null) return Promise.reject(new ConnectError('Нет соединения с сервером', Code.Unavailable));
		const id = core.mutate(mutationField(kind), payload);
		return new Promise((resolve, reject) => this.mutations.set(id, {resolve, reject}));
	}

	directChannelOpened(channel: DirectChannel, peer: User | undefined): void {
		this.mirror.observeDirectChannel(channel, peer);
	}

	notificationSettingsObserved(row: NotificationSettings): void {
		this.mirror.observeNotification(row);
	}

	/** В очередь событий, за уже пришедшими — как `refreshUserSettings`. */
	refreshNotificationSettings(guildId: bigint): void {
		if (this.sessionId === null) return;
		const rows = this.mirror.context(Date.now(), deviceLocale()).notifications(guildId);
		this.pushDispatch(dispatch('USER_GUILD_SETTINGS_UPDATE', guildSettings(guildId, rows)), 0);
	}

	userSettings(): UserSettings | undefined {
		return this.mirror.userSettings();
	}

	userSettingsObserved(settings: UserSettings): void {
		this.mirror.observeUserSettings(settings);
	}

	/** В очередь событий, за уже пришедшими: Fluxer увидит настройки не раньше событий до них. */
	refreshUserSettings(): void {
		const settings = this.mirror.userSettings();
		if (this.sessionId === null || settings === undefined) return;
		this.pushDispatch(dispatch('USER_SETTINGS_UPDATE', accountSettings(settings, deviceLocale())), 0);
	}

	// --- Обработка событий Fluxer ---

	isDispatchActive(receipt: GatewayDispatchReceipt): boolean {
		return receipt.generation === this.dispatchGeneration && !this.completedReceipts.has(receipt);
	}

	completeDispatchProcessing(receipt: GatewayDispatchReceipt): void {
		if (!this.isDispatchActive(receipt)) return;
		this.completedReceipts.add(receipt);
		this.consecutiveFailures = 0;
	}

	/** Как у Fluxer: событие не легло — состояние клиента неполно, нужна новая сессия и полный READY. */
	failDispatchProcessing(receipt: GatewayDispatchReceipt, error: unknown): void {
		if (!this.isDispatchActive(receipt)) return;
		this.completedReceipts.add(receipt);
		this.log.error(`Gateway dispatch processing failed at sequence ${receipt.sequence}`, error);
		this.restartSession('событие не обработано');
	}

	// --- Кадры клиента ---

	updatePresence(
		status: string,
		_afk?: boolean,
		_mobile?: boolean,
		_customStatus?: GatewayCustomStatusPayload | null,
	): void {
		// «Отошёл», «с телефона» и свой статус-текст в контракте ядра пока не бывают.
		this.status = presenceStatus(status);
		this.send({case: 'updatePresence', value: {status: this.status}});
	}

	/**
	 * Поиск (`query`) — одним запросом ядру. Список id — запросами по 100 (предел ядра), каждый со
	 * своим nonce; Fluxer видит один ответ со своим nonce.
	 */
	requestGuildMembers(params: {
		guildId?: string;
		guildIds?: Array<string>;
		query?: string;
		limit?: number;
		userIds?: Array<string>;
		presences?: boolean;
		nonce?: string;
	}): void {
		if (!this.isConnected()) return;
		const guildIds = params.guildIds?.length ? [...new Set(params.guildIds)] : params.guildId ? [params.guildId] : [];
		const userIds = [...new Set(params.userIds ?? [])].map(snowflake);
		for (const guildId of guildIds) {
			if (guildId.length === 0) continue;
			if (userIds.length === 0) {
				const [nonce] = this.mirror.openMemberRequest(params.nonce);
				this.send({
					case: 'requestMembers',
					value: {guildId: snowflake(guildId), query: params.query ?? '', limit: params.limit ?? 0, nonce},
				});
				continue;
			}
			const parts = Math.ceil(userIds.length / MEMBERS_BY_ID_LIMIT);
			const nonces = this.mirror.openMemberRequest(params.nonce, parts);
			nonces.forEach((nonce, part) => {
				const ids = userIds.slice(part * MEMBERS_BY_ID_LIMIT, (part + 1) * MEMBERS_BY_ID_LIMIT);
				this.send({case: 'requestMembers', value: {guildId: snowflake(guildId), userIds: ids, nonce}});
			});
		}
	}

	/**
	 * Из подписки Fluxer у ядра есть слежка за присутствием (`members`), список участников канала
	 * (`member_list_channels`, Р76; построчно — по `member_list_ops`, Р372) и ветки (`threads`,
	 * `thread_member_lists`, Р360). Фокус ядро берёт не отсюда, а из выбранного канала и чатов рядом
	 * (`GatewayFocus`, Р367); `sync` ему не нужен.
	 */
	updateGuildSubscriptions(params: {subscriptions: GatewayGuildSubscriptions}): void {
		if (!this.isConnected()) return;
		for (const [guildId, subscription] of Object.entries(params.subscriptions)) {
			if (subscription.members !== undefined) {
				this.send({
					case: 'watchPresence',
					value: {guildId: snowflake(guildId), userIds: subscription.members.map(snowflake)},
				});
			}
			if (subscription.member_list_channels !== undefined) {
				this.subscribeMemberList(
					guildId,
					subscription.member_list_channels,
					subscription.member_list_ops === MEMBER_LIST_ROW_OPS,
				);
			}
			if (
				KitsulanCapabilities.threads &&
				(subscription.threads !== undefined || subscription.thread_member_lists !== undefined)
			) {
				this.subscribeThreads(guildId, subscription.threads, subscription.thread_member_lists);
			}
		}
	}

	/** Ветки гильдии (Р360): незаданная часть подписки Fluxer остаётся прежней; ядру — подписка целиком. */
	private subscribeThreads(guildId: string, active: boolean | undefined, lists: ReadonlyArray<string> | undefined): void {
		const current = this.threadSubs.get(guildId) ?? {active: false, lists: []};
		const next = {active: active ?? current.active, lists: lists ?? current.lists};
		if (next.active === current.active && next.lists.join() === current.lists.join() && this.threadSubs.has(guildId)) {
			return;
		}
		if (!next.active && next.lists.length === 0) this.threadSubs.delete(guildId);
		else this.threadSubs.set(guildId, next);
		this.send({
			case: 'subscribeThreads',
			value: {guildId: snowflake(guildId), active: next.active, memberListThreadIds: next.lists.map(snowflake)},
		});
	}

	/**
	 * У Fluxer списков на гильдию может быть несколько, у ядра — один: берётся последний канал с
	 * диапазонами. Пустые диапазоны отписывают, только если это канал текущей подписки, — иначе
	 * запоздалая отписка старого канала сняла бы новый. `rowOps` — клиент применяет изменения по строкам
	 * (Р372): ядро шлёт версию окна и операции вставки, замены и удаления строки.
	 */
	private subscribeMemberList(
		guildId: string,
		channels: Record<string, Array<[number, number]>>,
		rowOps: boolean,
	): void {
		const entries = Object.entries(channels);
		const wanted = entries.filter(([, ranges]) => ranges.length > 0).at(-1);
		const current = this.memberLists.get(guildId);
		if (wanted !== undefined) {
			const [channelId, ranges] = wanted;
			this.memberLists.set(guildId, channelId);
			this.send({
				case: 'subscribeMemberList',
				value: {
					guildId: snowflake(guildId),
					channelId: snowflake(channelId),
					ranges: ranges.slice(0, MEMBER_LIST_RANGES).map(([start, end]) => ({start, end})),
					rowOps,
				},
			});
		} else if (current !== undefined && entries.some(([channelId]) => channelId === current)) {
			this.memberLists.delete(guildId);
			this.send({
				case: 'subscribeMemberList',
				value: {guildId: snowflake(guildId), channelId: snowflake(current), ranges: []},
			});
		}
	}

	/**
	 * Голос (Ш7): op 4 Fluxer → `UpdateVoiceState` ядра. Канал без гильдии — звонок в личном канале
	 * (Р283): у ядра это гильдия 0. Выход Fluxer шлёт и без гильдии — тогда она от последнего входа; выход
	 * из звонка ядро находит само. Кадр с номером другого своего устройства (Р369) — ядру как есть: вход,
	 * выход и журнал звонка этого устройства он не трогает.
	 */
	updateVoiceStateExplicit(params: GatewayVoiceStateUpdateParams): boolean {
		if (this.core === null) return false;
		const own = !params.connection_id || params.connection_id === this.voiceConnectionId;
		const entry = this.voiceEntry;
		// Флаги, пока ядро держит номер для входа (Р369): Fluxer номера ещё не знает — уйдут вторым шагом.
		if (
			own &&
			!params.connection_id &&
			entry?.reserved != null &&
			params.channel_id !== null &&
			params.channel_id === entry.params.channel_id
		) {
			entry.params = params;
			return true;
		}
		const entering =
			own && params.channel_id !== null && (!params.connection_id || params.channel_id !== this.voiceChannelId);
		if (entering) {
			this.voiceEntry = {params, retries: 0, reserved: null, legacy: false, latencies: []};
			if (!params.connection_id) this.voiceConnectionId = null;
		}
		this.queueVoice(params, entering, own);
		return true;
	}

	/**
	 * Кадр голоса — после предыдущих. Вход — с задержками до голосовых узлов (Р341, `nodeLatencies`): по
	 * ним ядро выбирает узел нового звонка. Зашифрованный звонок (Ш7д) — с блоком журнала, когда номер
	 * подключения известен: своё подключение в другой канал — сразу; новое — после `VoiceConnectionReserved`
	 * (`sendEntryBlock`, Р369); ядро до Р369 — сразу, участником-человеком.
	 */
	private queueVoice(params: GatewayVoiceStateUpdateParams, entering: boolean, own = true): void {
		const guildId = params.guild_id ?? (params.channel_id === null ? (this.voiceGuildId ?? '0') : '0');
		if (own) {
			this.voiceGuildId = params.channel_id === null ? null : guildId;
			this.voiceChannelId = params.channel_id;
			if (params.channel_id === null) {
				this.voiceEntry = null;
				this.voiceConnectionId = null;
				CallE2EE.onLeft();
			}
		}
		const channelId = params.channel_id === null ? 0n : snowflake(params.channel_id);
		const entry = entering ? this.voiceEntry : null;
		this.voiceQueue = this.voiceQueue.then(async () => {
			let e2eBlock = new Uint8Array();
			if (entry !== null) {
				const measuring = nodeLatencies(currentVoiceNodes());
				const connectionId = params.connection_id ? snowflake(params.connection_id) : null;
				if (connectionId !== null || entry.legacy) {
					e2eBlock = await this.entryBlock(snowflake(guildId), channelId, entry.legacy ? null : connectionId);
				}
				entry.latencies = await measuring;
			}
			this.send({
				case: 'updateVoiceState',
				value: {
					guildId: snowflake(guildId),
					channelId,
					connectionId: params.connection_id ? snowflake(params.connection_id) : 0n,
					selfMute: params.self_mute,
					selfDeaf: params.self_deaf,
					selfVideo: params.self_video,
					selfStream: params.self_stream,
					watching: watchedConnections(params.viewer_stream_keys),
					e2eBlock,
					nodeLatencies: (entry?.latencies ?? []).map(({nodeId, rttMs}) => ({nodeId, rttMs})),
				},
			});
		});
	}

	/** Вход в зашифрованный звонок, второй шаг (Р369): блок журнала для удержанного номера. */
	private sendEntryBlock(entry: VoiceEntry, guildId: bigint, channelId: bigint): void {
		const connectionId = entry.reserved;
		if (connectionId === null) return;
		this.voiceQueue = this.voiceQueue.then(async () => {
			// Пока готовился блок, человек вышел или вошёл заново.
			if (this.voiceEntry !== entry) return;
			const e2eBlock = await this.entryBlock(guildId, channelId, connectionId);
			if (this.voiceEntry !== entry) return;
			const params = entry.params;
			this.send({
				case: 'updateVoiceState',
				value: {
					guildId,
					channelId,
					connectionId,
					selfMute: params.self_mute,
					selfDeaf: params.self_deaf,
					selfVideo: params.self_video,
					selfStream: params.self_stream,
					watching: watchedConnections(params.viewer_stream_keys),
					e2eBlock,
					nodeLatencies: entry.latencies.map(({nodeId, rttMs}) => ({nodeId, rttMs})),
				},
			});
		});
	}

	/** Блок журнала для входа участником `connectionId` (`null` — человеком, ядро до Р369). */
	private async entryBlock(
		guildId: bigint,
		channelId: bigint,
		connectionId: bigint | null,
	): Promise<Uint8Array<ArrayBuffer>> {
		try {
			return new Uint8Array(await CallE2EE.prepareEntry(guildId, channelId, connectionId));
		} catch (error) {
			// Отказ скажет ядро: без блока в зашифрованный звонок оно не пустит.
			this.log.warn('блок журнала звонка не готов', error);
			return new Uint8Array();
		}
	}

	/** Токен (`VoiceServerUpdated`) — этому устройству: его подключение или вход, который ещё ждёт номера. */
	private ownsVoiceServer(connectionId: bigint, channelId: bigint): boolean {
		if (this.voiceConnectionId !== null) return this.voiceConnectionId === id(connectionId);
		return this.voiceEntry !== null && this.voiceEntry.params.channel_id === id(channelId);
	}

	sendVoiceSignal(_params: GatewayVoiceSignalParams): VoiceSignalSendResult {
		return VoiceSignalSendResult.Unsent;
	}

	// Счётчики гильдий ядро присылает само (`GuildCountsUpdated`), запроса для них нет.
	requestGuildCounts(_guildIds: Array<string>): void {}

	// Счётчиков участников канала в контракте нет.
	requestChannelMemberCounts(_params: {guildId: string; channelIds: Array<string>; nonce?: string}): void {}

	// Повторный запрос после нового ответа может завершиться раньше предыдущего.
	private readonly unreadRequests = new Map<string, symbol>();

	requestForumUnreads(params: {
		guild_id: string;
		channel_id: string;
		threads: Array<{thread_id: string; ack_message_id: string}>;
	}): void {
		const generation = this.coreGeneration;
		const batch = Symbol();
		for (const entry of params.threads) this.unreadRequests.set(entry.thread_id, batch);
		void this.rpc().thread.getForumUnreads({
			channelId: snowflake(params.channel_id),
			threads: params.threads.map((entry) => ({
				threadId: snowflake(entry.thread_id),
				ackMessageId: snowflake(entry.ack_message_id),
			})),
		}).then((response) => {
			if (generation !== this.coreGeneration || !this.isConnected()) return;
			const counts = new Map(response.threads.map((entry) => [id(entry.threadId), entry.count]));
			const threads = params.threads
				.filter((entry) => this.unreadRequests.get(entry.thread_id) === batch)
				.map(({thread_id}) => ({
					thread_id,
					count: counts.get(thread_id),
					missing: !counts.has(thread_id),
				}));
			this.pushDispatch(dispatch('FORUM_UNREADS', {...params, threads}), 0);
		}).catch((error) => this.log.warn('Не удалось получить счётчики ответов форума', error)).finally(() => {
			for (const {thread_id} of params.threads) {
				if (this.unreadRequests.get(thread_id) === batch) this.unreadRequests.delete(thread_id);
			}
		});
	}

	private send(kind: ClientFrameKind): void {
		this.core?.sendFrame(toBinary(ClientFrameSchema, create(ClientFrameSchema, {kind})));
	}

	// --- Ядро ---

	private startCore(): void {
		const generation = ++this.coreGeneration;
		this.coreStarting = true;
		const session = {
			gatewayUrl: this.options.gatewayUrl,
			rpcBaseUrl: this.options.rpcBaseUrl,
			token: this.token,
			status: this.status,
		};
		createGatewayCore(session, (event) => this.receive(generation, event)).then(
			(core) => {
				if (generation !== this.coreGeneration) {
					core.free();
					return;
				}
				this.coreStarting = false;
				this.core = core;
				// Режим первой сессии — до `start`: он уходит в `Sync`.
				this.watchFocus(core);
				core.start();
			},
			(error: unknown) => {
				if (generation !== this.coreGeneration) return;
				this.coreStarting = false;
				this.log.error('Не удалось загрузить ядро клиента', error);
				this.setState(GatewayState.Reconnecting);
				this.scheduleCoreStart(CORE_LOAD_RETRY_MS);
			},
		);
	}

	private stopCore(): void {
		this.coreGeneration += 1;
		this.cancelPlannedReconnect();
		// Ждущие события — от остановленного ядра.
		this.held.length = 0;
		if (this.holdTimer !== null) {
			clearTimeout(this.holdTimer);
			this.holdTimer = null;
		}
		this.coreStarting = false;
		this.cancelCoreStart();
		const core = this.core;
		this.core = null;
		this.unwatchFocus?.();
		this.unwatchFocus = null;
		// Подписки помнило ядро; новое начнёт с чистого листа, Fluxer подпишется заново.
		this.memberLists.clear();
		this.threadSubs.clear();
		// Очередь мутаций была в ядре: ждущим — отказ, как при обрыве вызова.
		for (const pending of this.mutations.values()) {
			pending.reject(new ConnectError('Нет соединения с сервером', Code.Unavailable));
		}
		this.mutations.clear();
		if (core !== null) {
			core.stop();
			core.free();
		}
	}

	/** Режим и фокус — ядру сразу и при каждой смене; одинаковый фокус ядро не пересылает. */
	private watchFocus(core: GatewayCore): void {
		this.unwatchFocus?.();
		this.unwatchFocus = reaction(
			gatewayFocus,
			(focus) =>
				core.focus(
					focus.passive,
					focus.guildId === null ? 0n : snowflake(focus.guildId),
					BigUint64Array.from(focus.channelIds, snowflake),
				),
			{fireImmediately: true, equals: compareStructural},
		);
	}

	private scheduleCoreStart(delayMs: number): void {
		this.cancelCoreStart();
		this.restartTimer = window.setTimeout(() => {
			this.restartTimer = null;
			if (this.core === null && !this.coreStarting) this.startCore();
		}, delayMs);
	}

	private cancelCoreStart(): void {
		if (this.restartTimer !== null) {
			clearTimeout(this.restartTimer);
			this.restartTimer = null;
		}
	}

	/** Новая сессия с полным READY: ядро забывает свою, Fluxer отбрасывает недоставленное. */
	private restartSession(reason: string): void {
		this.consecutiveFailures += 1;
		const delay = restartDelayMs(this.consecutiveFailures);
		this.log.warn(`Restarting the gateway session in ${delay} ms: ${reason}`);
		this.emits.discard();
		this.stopCore();
		this.clearSession();
		this.setState(GatewayState.Reconnecting);
		this.scheduleCoreStart(delay);
	}

	private clearSession(): void {
		this.sessionId = null;
		this.dispatchGeneration += 1;
		this.mirror.clear();
	}

	/**
	 * Ядро зовёт обработчик изнутри своего цикла; Fluxer получает событие позже, в своей задаче:
	 * его обработчики могут остановить и освободить ядро.
	 */
	private receive(generation: number, event: CoreEvent): void {
		queueMicrotask(() => {
			if (generation !== this.coreGeneration) return;
			try {
				this.handleCoreEvent(event);
			} catch (error) {
				this.log.error('Не удалось перевести кадр шлюза', error);
				this.restartSession('кадр не переведён');
			}
		});
	}

	private rpc(): KitsulanApi {
		this.api ??= createKitsulanApi(this.options.rpcBaseUrl, () => this.token);
		return this.api;
	}

	/**
	 * Событие с вложениями, для неймспейса которых нет билета, ждёт его (не дольше `TICKET_WAIT_MS`);
	 * пока ждёт, следом ждут и остальные события ядра.
	 */
	private handleCoreEvent(event: CoreEvent): void {
		const decoded = decodeCoreEvent(event);
		const missing = new Map<string, {message: Message; hex: string}>();
		for (const message of messagesWithAttachments(decoded)) {
			for (const hex of messageFileHashes(message)) {
				if (this.attachmentTickets.missing(message.guildId, message.channelId, hex)) {
					missing.set(`${message.channelId}:${hex}`, {message, hex});
				}
			}
		}
		if (this.held.length === 0 && missing.size === 0) {
			this.applyCoreEvent(decoded);
			return;
		}
		const generation = this.coreGeneration;
		this.held.push(() => {
			if (generation === this.coreGeneration) this.applyCoreEvent(decoded);
		});
		for (const {message, hex} of missing.values()) {
			this.ticketsAwaited += 1;
			void this.attachmentTickets.ensure(message.guildId, message.channelId, hex, message.messageId).finally(() => {
				this.ticketsAwaited -= 1;
				if (this.ticketsAwaited === 0) this.releaseHeld();
			});
		}
		this.holdTimer ??= window.setTimeout(() => this.releaseHeld(), TICKET_WAIT_MS);
	}

	private releaseHeld(): void {
		if (this.holdTimer !== null) {
			clearTimeout(this.holdTimer);
			this.holdTimer = null;
		}
		for (const run of this.held.splice(0)) {
			try {
				run();
			} catch (error) {
				this.log.error('Не удалось перевести кадр шлюза', error);
				this.restartSession('кадр не переведён');
				return;
			}
		}
	}

	private applyCoreEvent(event: DecodedCoreEvent): void {
		switch (event.type) {
			case 'state':
				this.handleCoreState(event.state);
				return;
			case 'frame':
				this.handleFrame(event.frame, event.byteSize);
				return;
			case 'changes':
				this.handleChanges(event.guildId, event.channelId, event.response, event.byteSize);
				return;
			case 'fatal':
				this.handleFatal(event.code);
				return;
		}
	}

	/**
	 * «Соединено» Fluxer узнаёт с READY или RESUMED, как от своего сокета, а не раньше. «Отключено»
	 * ядро говорит только перед `fatal` или после своей остановки — оба случая ведёт этот сокет.
	 */
	private handleCoreState(state: 'connecting' | 'connected' | 'reconnecting' | 'disconnected'): void {
		if (state === 'connecting') {
			this.setState(GatewayState.Connecting);
		} else if (state === 'reconnecting') {
			// Плановый обрыв — Fluxer узнает о нём, только если переподключение затянулось (Р354).
			if (this.plannedReconnectTimer !== null) return;
			this.reportConnectionLost();
		}
	}

	private reportConnectionLost(): void {
		this.emits.push(0, null, () =>
			this.emit('disconnect', {code: 1006, reason: 'Connection lost', wasClean: false}),
		);
		this.setState(GatewayState.Reconnecting);
	}

	/** Сервер попросил переподключиться (`Reconnect`): обрыв плановый (Р354). */
	private startPlannedReconnect(): void {
		this.cancelPlannedReconnect();
		this.plannedReconnectTimer = window.setTimeout(() => {
			this.plannedReconnectTimer = null;
			this.log.warn('Planned reconnect is taking long: reporting the connection as lost');
			this.reportConnectionLost();
		}, PLANNED_RECONNECT_GRACE_MS);
	}

	private cancelPlannedReconnect(): void {
		if (this.plannedReconnectTimer === null) return;
		clearTimeout(this.plannedReconnectTimer);
		this.plannedReconnectTimer = null;
	}

	private handleFrame(frame: ServerFrame, byteSize: number): void {
		switch (frame.kind.case) {
			case 'synced':
				this.handleSynced(frame.kind.value, byteSize);
				return;
			case 'reconnect':
				this.startPlannedReconnect();
				return;
			case 'resumed':
				this.cancelPlannedReconnect();
				// Пропущенное за разрыв в журнале звонка — догнать (Ш7д).
				CallE2EE.onReconnected();
				// Экономия трафика (Р367): описание инстанса — после переподключения, а не раз в 5 минут.
				refreshInstanceAfterReconnect();
				this.setState(GatewayState.Connected);
				this.emits.push(0, null, () => this.emit('resumed', {}));
				this.pushDispatch({type: 'RESUMED', data: {}}, 0);
				return;
			case 'event':
				this.handleEvent(frame.kind.value, byteSize);
				return;
			case 'mutationResult': {
				const result = frame.kind.value;
				// Мутации ядра (отметки прочитанного) интерфейс не ждёт — их ответов в карте нет.
				this.mutations.get(result.mutationId)?.resolve(result);
				this.mutations.delete(result.mutationId);
				return;
			}
			default:
				// Hello и прочее служебное — дело ядра.
				return;
		}
	}

	/** Новая сессия (Ш5.3б): `Synced` ядра — READY Fluxer. */
	private handleSynced(synced: Synced, byteSize: number): void {
		this.cancelPlannedReconnect();
		// Новая сессия ядра в том же ядре клиента (Resume не принят: копию ядра обновили или сессия истекла)
		// для Fluxer — та же (Р354): иначе он выбросит загруженные сообщения. Пропуски загруженных каналов
		// ядро клиента догоняет само, по `pts` из этого `Synced`. Новую сессию Fluxer видит только после
		// перезапуска ядра клиента (`restartSession`).
		const data = {...readyPayload(synced, deviceLocale()), session_id: this.sessionId ?? sessionIdOf(synced)};
		this.mirror.observeSynced(synced);
		// Главная инстанса и лобби сообществ — свои хранилища, мимо READY Fluxer (Ш5.4а, Ш5.4в2).
		HomeStore.applySynced(synced);
		LobbyStore.applySynced(synced);
		// Наследники сообществ (Р288) — тоже своё хранилище.
		GuildHeirs.applySynced(synced);
		// Состав сообществ — сигнал странице «Участники»: за время без связи могли вступить.
		MemberRoster.applySynced();
		// Зашифрованный звонок (Ш7д): команды этого инстанса; новая сессия — догнать журнал звонка.
		CallE2EE.bind(this.rpc());
		CallE2EE.onReconnected();
		// Сборка веб-клиента на сервере (Р279) — если страница открыта с этого сервера.
		ClientUpdate.observeSynced(synced.clientBuild, this.servesPage());
		// Экономия трафика (Р367): описание инстанса — после переподключения (первую сессию гасит предел частоты).
		refreshInstanceAfterReconnect();
		// Аватары и баннеры (Р22): билет на `kitsulan:instance` — до READY: Fluxer считает адреса один раз.
		ProfileImages.start(this.rpc(), synced.profileImages);
		this.sessionId = data.session_id;
		this.log.info(`Gateway READY, session=${this.sessionId}`);
		this.setState(GatewayState.Connected);
		this.emits.push(0, null, () => this.emit('ready', data));
		this.pushDispatch({type: 'READY', data}, byteSize);
		// Идущие звонки в личных (Р283) — после READY, как у сервера Fluxer.
		for (const item of this.calls.synced(synced.directCalls)) this.pushDispatch(item, 0);
	}

	/** Страница открыта с сервера этого сокета: его сборка клиента — сборка страницы (Р279). */
	private servesPage(): boolean {
		try {
			return new URL(this.options.rpcBaseUrl, window.location.href).origin === window.location.origin;
		} catch {
			return false;
		}
	}

	private handleEvent(event: Event, byteSize: number): void {
		// Визит виден интерфейсу, но не попадает в хранилище членств и pts ядра.
		if (event.kind.case === 'visitEvent') {
			const kind = event.kind.value.kind;
			if (!kind.case) return;
			if (kind.case === 'opened') {
				event = create(EventSchema, {kind: {case: 'guildCreated', value: kind.value}});
			} else if (kind.case === 'ended') {
				event = create(EventSchema, {kind: {case: 'guildDeleted', value: kind.value}});
			} else {
				event = create(EventSchema, {kind});
			}
		}
		// Пассивный режим (Р367): головы каналов вне фокуса — непрочитанное Fluxer. Догонять отставший
		// канал ядро будет само, когда он войдёт в фокус.
		if (event.kind.case === 'channelHeads') {
			this.applyHeads(event.kind.value.heads, byteSize);
			return;
		}
		// Журнал зашифрованного звонка (Ш7д) — не событие Fluxer.
		if (event.kind.case === 'callChainUpdated') {
			CallE2EE.onChainUpdated(event.kind.value);
			return;
		}
		// Вход в зашифрованный звонок, второй шаг (Р369): ядро удержало номер — блок журнала с ним.
		if (event.kind.case === 'voiceConnectionReserved') {
			const {guildId, channelId, connectionId} = event.kind.value;
			const entry = this.voiceEntry;
			if (entry === null || entry.reserved !== null || entry.params.channel_id !== id(channelId)) return;
			entry.reserved = connectionId;
			this.voiceConnectionId = id(connectionId);
			this.sendEntryBlock(entry, guildId, channelId);
			return;
		}
		// Вход принят: звонок начинается со своего блока журнала — до того, как Fluxer подключит комнату.
		if (event.kind.case === 'voiceServerUpdated') {
			const {guildId, channelId, connectionId, e2ee} = event.kind.value;
			// Токен другого своего устройства (перенос, переезд звонка; Р369) — не этому.
			if (!this.ownsVoiceServer(connectionId, channelId)) return;
			this.voiceConnectionId = id(connectionId);
			this.voiceEntry = null;
			CallE2EE.onVoiceServer(guildId, channelId, connectionId, e2ee);
			// Потолки видео мог снизить администратор (Р323), а видео сверх них ядро выкидывает из звонка
			// (Р339): при каждом входе в голос — свежие пределы инстанса, после выкидывания вход их и берёт.
			RuntimeConfig.revalidateDiscovery().catch((error: unknown) => {
				this.log.warn('не обновить пределы инстанса при входе в голос', error);
			});
		}
		if (event.kind.case === 'voiceRejected') {
			const {guildId, channelId, reason} = event.kind.value;
			// Журнал ушёл вперёд, пока готовился блок, — войти снова с новым.
			const entry = this.voiceEntry;
			if (reason === VoiceRejectReason.E2E_STALE && entry !== null && entry.retries < E2E_STALE_RETRIES) {
				entry.retries += 1;
				if (entry.reserved !== null) this.sendEntryBlock(entry, guildId, channelId);
				else this.queueVoice(entry.params, true);
				return;
			}
			// Ядро до Р369 номер не удерживает, а сразу требует блок: войти участником-человеком (ещё один
			// выпуск).
			if (
				reason === VoiceRejectReason.E2E_REQUIRED &&
				entry !== null &&
				entry.reserved === null &&
				!entry.legacy &&
				!entry.params.connection_id
			) {
				entry.legacy = true;
				this.queueVoice(entry.params, true);
				return;
			}
			// Вход кончился; удержанный номер ядро отпустило.
			if (entry !== null) {
				if (entry.reserved !== null && this.voiceConnectionId === id(entry.reserved)) this.voiceConnectionId = null;
				this.voiceEntry = null;
			}
			CallE2EE.onRejected();
			const code = VOICE_REJECTS[reason] ?? GatewayErrorCodes.VOICE_TOKEN_FAILED;
			this.emits.push(0, null, () =>
				this.emit('gatewayError', {code, message: `голос: отказ ядра в канале ${id(channelId)}`}),
			);
			return;
		}
		if (event.kind.case === 'clientUpdate') {
			ClientUpdate.applyEvent(event.kind.value, this.servesPage());
			return;
		}
		// Новое устройство вошло с подтверждением с другого (Ш5.5) — человеку на виду.
		if (event.kind.case === 'newLogin') {
			showNewLogin(event.kind.value);
			return;
		}
		// Звонок в личном канале (Р283): начало, изменение или конец — решает переводчик звонков.
		if (event.kind.case === 'directCallUpdated') {
			const call = event.kind.value.call;
			if (call !== undefined) this.pushDispatch(this.calls.updated(call), byteSize);
			return;
		}
		if (event.kind.case === 'directCallEnded') {
			this.pushDispatch(this.calls.ended(event.kind.value.channelId), byteSize);
			return;
		}
		const dispatches = translateEvent(event, this.mirror.context(Date.now(), deviceLocale()));
		this.mirror.observeEvent(event);
		HomeStore.applyEvent(event);
		LobbyStore.applyEvent(event);
		GuildHeirs.applyEvent(event);
		MemberRoster.applyEvent(event);
		for (const item of dispatches) this.pushDispatch(item, Math.ceil(byteSize / dispatches.length));
	}

	/**
	 * Догонка канала. Ядро присылает её раньше придержанных после пропуска событий, и в очереди
	 * она стоит перед ними же. Новое или правка — решает то, что Fluxer знает в момент применения:
	 * события перед догонкой в очереди к нему ещё не дошли.
	 */
	private handleChanges(
		guildId: bigint,
		channelId: bigint,
		response: GetChannelChangesResponse,
		byteSize: number,
	): void {
		const result = response.result;
		if (result.case === undefined) return;
		this.mirror.observeUsers(result.value.users);
		const generation = this.dispatchGeneration;
		this.emits.push(byteSize, CATCH_UP_SCHEDULE, () => {
			if (generation !== this.dispatchGeneration) return;
			const context = this.mirror.context(Date.now(), deviceLocale());
			try {
				if (result.case === 'tooLong') {
					replaceWithLatestPage(latestPage(channelId, result.value, context));
					return;
				}
				const known = knownChannelMessages(id(channelId));
				const dispatches = channelChanges(result.value, {guildId, channelId}, known, context);
				for (const item of dispatches) this.emit('dispatch', this.delivery(item, 0));
			} catch (error) {
				this.log.error('Не удалось применить догонку канала', error);
				this.restartSession('догонка канала не применена');
			}
		});
	}

	/** Головы — по сообществам, в очереди событий за теми, что пришли раньше. */
	private applyHeads(heads: ReadonlyArray<ChannelState>, byteSize: number): void {
		const byGuild = new Map<string, Record<string, string>>();
		for (const head of heads) {
			if (head.guildId === 0n || head.lastMessageId === 0n) continue;
			const guildId = id(head.guildId);
			const channels = byGuild.get(guildId) ?? {};
			channels[id(head.channelId)] = id(head.lastMessageId);
			byGuild.set(guildId, channels);
		}
		if (byGuild.size === 0) return;
		const generation = this.dispatchGeneration;
		this.emits.push(byteSize, CATCH_UP_SCHEDULE, () => {
			if (generation !== this.dispatchGeneration) return;
			for (const [guildId, channels] of byGuild) applyChannelHeads(guildId, channels);
		});
	}

	private pushDispatch(item: Dispatch, byteSize: number): void {
		const delivery = this.delivery(item, byteSize);
		this.emits.push(byteSize, item.type, () => this.emit('dispatch', delivery));
	}

	private delivery(item: Dispatch, byteSize: number): GatewayDispatchDelivery {
		return {
			type: item.type,
			data: item.data,
			retainedByteSize: byteSize,
			receipt: {sequence: ++this.dispatchSequence, generation: this.dispatchGeneration},
		};
	}

	/**
	 * Токен не принят или сессия отозвана — путь Fluxer «аутентификация не удалась» (его код 4004):
	 * выход из учётной записи. Чужая версия протокола — неисправимая ошибка клиента.
	 */
	private handleFatal(code: number): void {
		this.log.error(`Gateway closed for good: ${code}`);
		this.stopCore();
		this.clearSession();
		if (code === 4003 || code === 4009) {
			this.emits.push(0, null, () =>
				this.emit('disconnect', {
					code: GatewayCloseCodes.AUTHENTICATION_FAILED,
					reason: code === 4003 ? 'Authentication failed' : 'Session revoked',
					wasClean: true,
				}),
			);
		} else {
			this.emits.push(0, null, () =>
				this.emit('fatalError', new Error(`Gateway protocol is not supported by the instance (close ${code})`)),
			);
		}
		this.setState(GatewayState.Disconnected);
	}

	private setState(next: GatewayState): void {
		if (this.state === next) return;
		const previous = this.state;
		this.state = next;
		this.log.debug(`Gateway state ${previous} -> ${next}`);
		this.emits.push(0, null, () => this.emit('stateChange', next, previous));
	}
}

/**
 * Чьи показы экрана смотрит подключение (Ш7г): ключи стримов Fluxer (`сообщество:канал:подключение`,
 * `dm:канал:подключение`) → номера подключений; чужое и битое ядро отбросит само.
 */
function watchedConnections(keys: ReadonlyArray<string> | undefined): Array<bigint> {
	const ids: Array<bigint> = [];
	for (const key of keys ?? []) {
		const connectionId = parseStreamKey(key)?.connectionId;
		if (connectionId !== undefined && /^\d+$/.test(connectionId)) ids.push(BigInt(connectionId));
	}
	return ids;
}
