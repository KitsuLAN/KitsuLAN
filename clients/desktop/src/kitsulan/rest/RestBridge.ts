// SPDX-License-Identifier: AGPL-3.0-or-later

import {HttpError} from '@app/features/platform/types/EndpointError';
import type {HttpMethod, RestRequestOptions, RestResponse} from '@app/features/platform/types/TransportTypes';
import type {TranslateContext} from '@app/kitsulan/gateway/translate/Dispatch';
import type {MutationKind} from '@app/kitsulan/rest/Mutations';
import {createKitsulanApi, type KitsulanApi, kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {Code, ConnectError} from '@connectrpc/connect';
import type {AttachmentTickets} from '@kitsulan/files/src/AttachmentTickets';
import {ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import type {DirectChannel} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import type {MutationResult} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {NotificationSettings, UserSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import type {Thread} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';
import {errorText, fieldText} from '@app/kitsulan/ErrorTexts';

/**
 * Мост REST Fluxer → команды KitsuLAN (Р56). Фичи Fluxer шлют запросы «метод + путь» своего
 * API; мост переводит каждый в нашу команду Connect, а ответ — в форму, которую они ждут.
 * Через мост идут все запросы: маршрута нет — Fluxer получает 501, а не случайный запрос в ядро.
 */

/**
 * Сессия шлюза текущей учётной записи — то, что маршрутам нужно от неё: где живёт канал, кого
 * сессия знает в лицо, куда сообщить `pts` загруженной истории (один владелец `pts` — ядро, Р65)
 * и что уходит через шлюз, а не командой: «печатает…» и прочитанное.
 */
export interface BridgeGateway {
	/** Гильдия канала: 0n — личный канал; undefined — сессия такого канала не знает. */
	guildOf(channelId: bigint): bigint | undefined;
	/** Ветка из ответа команды (Р360): сессия узнаёт её раньше события — сообщения в ней найдут сообщество. */
	threadObserved(thread: Thread): void;
	translateContext(): TranslateContext;
	historyLoaded(guildId: bigint, channelId: bigint, pts: bigint): void;
	/** Nonce ядра для nonce Fluxer: повтор отправки — тот же, иначе новый случайный. */
	outgoingNonce(fluxerNonce: string | undefined): bigint;
	/** «Печатает…»: частоту держит ядро. */
	startTyping(guildId: bigint, channelId: bigint): void;
	/** Прочитано до сообщения: ядро сливает подтверждения канала и шлёт мутацию `AckRead` само. */
	ackRead(channelId: bigint, messageId: bigint): void;
	/**
	 * Мутация (Ш5.3г): тело запроса команды — в очередь ядра; ответ — когда сервер ответит, хоть после
	 * обрыва. Отказ сервера — в `MutationResult.error`; нет ядра — отказ промиса.
	 */
	mutate(kind: MutationKind, payload: Uint8Array): Promise<MutationResult>;
	/** Личный канал открыт командой: сессия узнаёт его раньше события `DirectChannelCreated`. */
	directChannelOpened(channel: DirectChannel, peer: User | undefined): void;
	/** Строка уведомлений из ответа команды: сессия берёт её, если она не старше известной. */
	notificationSettingsObserved(row: NotificationSettings): void;
	/** Показать Fluxer уведомления гильдии, известные сессии: его изменение не применилось, у ядра новее. */
	refreshNotificationSettings(guildId: bigint): void;
	/** Настройки аккаунта, известные сессии; до `Synced` — undefined. */
	userSettings(): UserSettings | undefined;
	/** Настройки из ответа команды или ошибки: сессия берёт их, если они новее её. */
	userSettingsObserved(settings: UserSettings): void;
	/** Показать Fluxer настройки, известные сессии: его изменение не применилось, у ядра новее. */
	refreshUserSettings(): void;
	/** Билеты на вложения учётной записи (Ш6а): мост берёт их у ядра, переводчик строит по ним адреса. */
	readonly attachmentTickets: AttachmentTickets;
}

export interface BridgeRequest {
	readonly method: HttpMethod;
	readonly path: string;
	readonly params: Readonly<Record<string, string>>;
	readonly query: URLSearchParams;
	readonly body: unknown;
	readonly api: KitsulanApi;
	/** Токен сессии этого устройства: смена пароля его не меняет, а Fluxer ждёт его в ответе. */
	readonly token: string | null;
	/** Причина действия модератора (у Fluxer — заголовок `X-Audit-Log-Reason`). */
	readonly reason?: string;
	/** null — шлюза ещё нет или запрос к другому инстансу. */
	readonly gateway: BridgeGateway | null;
	readonly signal?: AbortSignal;
	/** Ход отправки тела: у Fluxer — загрузки файлов сообщения. */
	readonly onProgress?: (event: ProgressEvent) => void;
}

export type BridgeHandler = (request: BridgeRequest) => Promise<unknown>;

export interface Route {
	readonly method: HttpMethod;
	readonly pattern: RegExp;
	readonly keys: ReadonlyArray<string>;
	readonly template: string;
	readonly handler: BridgeHandler;
	/**
	 * Адрес «подписанной» загрузки, который выдаёт сам мост (превью стрима, Ш7г): Fluxer зовёт его без
	 * сессии (`auth: 'none'`), а команде ядра нужна сессия этого устройства.
	 */
	readonly ownSession: boolean;
}

const reportedMissing = new Set<string>();

/** Маршрут вида `/channels/:channel_id/messages`; списки маршрутов — в `Routes.ts`. */
export function route(
	method: HttpMethod,
	template: string,
	handler: BridgeHandler,
	options: {ownSession?: boolean} = {},
): Route {
	const keys: Array<string> = [];
	const source = template.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/:(\w+)/g, (_match, key: string) => {
		keys.push(key);
		return '([^/]+)';
	});
	return {
		method,
		pattern: new RegExp(`^${source}$`),
		keys,
		template,
		handler,
		ownSession: options.ownSession ?? false,
	};
}

// Fluxer шлёт `/v1/…` к своему адресу API или полный адрес чужого инстанса.
function splitTarget(path: string, baseUrl: string | null): {base: string; path: string; query: URLSearchParams} {
	const url = new URL(path, baseUrl ?? 'http://invalid');
	const base = /^https?:/.test(path) ? url.origin : (baseUrl ?? url.origin);
	return {base: base.replace(/\/+$/, ''), path: url.pathname.replace(/^\/v\d+(?=\/)/, ''), query: url.searchParams};
}

export async function bridgeRequest<T>(
	routes: ReadonlyArray<Route>,
	method: HttpMethod,
	rawPath: string,
	options: RestRequestOptions,
	baseUrl: string | null,
	token: string | null,
	gateway: BridgeGateway | null,
): Promise<RestResponse<T>> {
	const target = splitTarget(rawPath, baseUrl);
	for (const [key, value] of Object.entries(options.query ?? {})) {
		if (value != null) target.query.set(key, String(value));
	}
	const found = routes.find((r) => r.method === method && r.pattern.test(target.path));
	if (found === undefined) {
		const key = `${method} ${target.path.replace(/\d{5,}/g, ':id')}`;
		if (!reportedMissing.has(key)) {
			reportedMissing.add(key);
			console.warn(`[kitsulan] нет маршрута для ${key}`);
		}
		throw fluxerError(method, rawPath, 501, APIErrorCodes.NOT_IMPLEMENTED, 'Пока не поддерживается');
	}
	const match = target.path.match(found.pattern) as RegExpMatchArray;
	const params = Object.fromEntries(found.keys.map((key, i) => [key, decodeURIComponent(match[i + 1])]));
	// Без сессии устройства (`auth: 'none'`) Fluxer передаёт токен другой учётной записи заголовком сам:
	// проверка сохранённой учётной записи, её выход, подтверждение входа с другого устройства (Ш5.5).
	// Адрес загрузки, выданный самим мостом, — с сессией этого устройства (`Route.ownSession`).
	const sessionToken =
		options.auth === 'none' && !found.ownSession ? (options.headers?.Authorization ?? null) : token;
	try {
		const body = await found.handler({
			method,
			path: target.path,
			params,
			query: target.query,
			body: options.body,
			api: createKitsulanApi(target.base, () => sessionToken),
			token: sessionToken,
			...(options.reason !== undefined && {reason: options.reason}),
			// Шлюз — у инстанса текущей учётной записи; полный адрес чужого инстанса его не получает.
			gateway: baseUrl !== null && target.base === baseUrl.replace(/\/+$/, '') ? gateway : null,
			signal: options.signal,
			...(options.onProgress !== undefined && {onProgress: options.onProgress}),
		});
		return {ok: true, status: body === undefined ? 204 : 200, headers: {}, body: body as T};
	} catch (error) {
		throw toHttpError(method, rawPath, error);
	}
}

/** Шлюз текущей учётной записи; нет его — 503: маршруту без сессии делать нечего. */
export function requireGateway(request: BridgeRequest): BridgeGateway {
	if (request.gateway === null) {
		const code = APIErrorCodes.SERVICE_UNAVAILABLE;
		throw fluxerError(request.method, request.path, 503, code, 'Нет соединения с сервером');
	}
	return request.gateway;
}

export function fluxerError(
	method: HttpMethod,
	path: string,
	status: number,
	code: string,
	message: string,
	errors?: ReadonlyArray<{path: string; code?: string; message: string}>,
): HttpError {
	return new HttpError({method, path, status, body: {code, message, ...(errors ? {errors} : {})}});
}

const STATUS_BY_CODE: Partial<Record<Code, number>> = {
	[Code.InvalidArgument]: 400,
	[Code.FailedPrecondition]: 400,
	[Code.Unauthenticated]: 401,
	[Code.PermissionDenied]: 403,
	[Code.NotFound]: 404,
	[Code.AlreadyExists]: 409,
	[Code.Aborted]: 409,
	[Code.ResourceExhausted]: 429,
	[Code.Unavailable]: 503,
};

const FLUXER_CODE_BY_CODE: Partial<Record<Code, string>> = {
	[Code.InvalidArgument]: APIErrorCodes.INVALID_FORM_BODY,
	[Code.FailedPrecondition]: APIErrorCodes.BAD_REQUEST,
	[Code.Unauthenticated]: APIErrorCodes.UNAUTHORIZED,
	[Code.PermissionDenied]: APIErrorCodes.MISSING_PERMISSIONS,
	[Code.NotFound]: APIErrorCodes.NOT_FOUND,
	[Code.AlreadyExists]: APIErrorCodes.CONFLICT,
	[Code.Aborted]: APIErrorCodes.CONFLICT,
	[Code.ResourceExhausted]: APIErrorCodes.RATE_LIMITED,
	[Code.Unavailable]: APIErrorCodes.SERVICE_UNAVAILABLE,
};

/** Причины ядра со своим кодом у Fluxer: на код клиент Fluxer показывает своё (паритет 2.2). */
const FLUXER_CODE_BY_REASON: Partial<Record<ErrorReason, string>> = {
	[ErrorReason.SAVED_MEDIA_LIMIT]: APIErrorCodes.MAX_FAVORITE_MEMES,
	[ErrorReason.BOOKMARK_LIMIT]: APIErrorCodes.MAX_BOOKMARKS,
	[ErrorReason.TIMED_OUT]: APIErrorCodes.COMMUNICATION_DISABLED,
	[ErrorReason.TEMPORARY_INVITE_REQUIRES_PRESENCE]: APIErrorCodes.TEMPORARY_INVITE_REQUIRES_PRESENCE,
	// Уровень проверки сообщества (паритет 2.3, Р364).
	[ErrorReason.ACCOUNT_TOO_NEW]: APIErrorCodes.ACCOUNT_TOO_NEW_FOR_GUILD,
	[ErrorReason.MEMBERSHIP_TOO_NEW]: APIErrorCodes.GUILD_VERIFICATION_REQUIRED,
	// Подписка новостного канала: 18+ и предупреждения (Р364).
	[ErrorReason.FOLLOW_TARGET_NOT_ADULT]: APIErrorCodes.FOLLOW_TARGET_NOT_AGE_RESTRICTED,
	[ErrorReason.FOLLOW_TARGET_NEEDS_WARNING]: APIErrorCodes.FOLLOW_TARGET_CONTENT_WARNING_REQUIRED,
	// Личные сообщения от участников запрещены во всех общих сообществах (Р364).
	[ErrorReason.SENSITIVE_MEDIA_BLOCKED]: APIErrorCodes.EXPLICIT_CONTENT_CANNOT_BE_SENT,
	[ErrorReason.MEMBER_DMS_DISABLED]: APIErrorCodes.COMMUNITY_MEMBER_DMS_DISABLED,
	// Второй фактор от модераторов (Р364).
	[ErrorReason.SHARED_THEME_LIMIT]: APIErrorCodes.SHARED_THEME_LIMIT,
	[ErrorReason.SECOND_FACTOR_REQUIRED]: APIErrorCodes.TWO_FACTOR_REQUIRED,
	// Форма жалобы изменилась, ответ по старой не сходится (Р365): окно Fluxer начинает заново.
	[ErrorReason.REPORT_FLOW_OUTDATED]: APIErrorCodes.REPORT_FLOW_OUTDATED,
};

/** Ошибка ядра → ошибка Fluxer `{code, message, errors}`; уже готовую HttpError пропускает. */
export function toHttpError(method: HttpMethod, path: string, error: unknown): unknown {
	if (error instanceof HttpError || !(error instanceof ConnectError)) return error;
	const detail = kitsulanError(error);
	const status = STATUS_BY_CODE[error.code] ?? 500;
	const code =
		(detail ? FLUXER_CODE_BY_REASON[detail.reason] : undefined) ??
		FLUXER_CODE_BY_CODE[error.code] ??
		APIErrorCodes.INTERNAL_SERVER_ERROR;
	const errors = detail?.fieldViolations.map((v) => ({path: v.field, message: fieldText(v)}));
	const httpError = fluxerError(method, path, status, code, detail ? errorText(detail) : error.rawMessage, errors);
	// Администратор мог изменить лимит после входа пользователя.
	if (detail?.reason === ErrorReason.BOOKMARK_LIMIT) {
		Object.assign(httpError.body as object, {max_bookmarks: Number(detail.params.max)});
	}
	if (detail && detail.retryAfterMs > 0) {
		Object.assign(httpError.body as object, {retry_after: detail.retryAfterMs / 1000, global: false});
	}
	return httpError;
}
