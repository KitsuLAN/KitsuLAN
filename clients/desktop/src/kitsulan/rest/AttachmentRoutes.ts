// SPDX-License-Identifier: AGPL-3.0-or-later
// Вложения (Ш6а): байты идут прямо в Kitsunebi, ядро выдаёт паспорта и ставит ссылки.
// - Отправка: Fluxer шлёт сообщение с файлами одним multipart-запросом. Мост готовит файлы по режиму
//   (Р213): «со сжатием» — картинки в WebP, с остального снимаются метаданные; «оригинал» — как есть.
//   Потом берёт у ядра паспорт загрузки на каждый файл, грузит его в Kitsunebi и отправляет сообщение
//   с BLAKE3 файлов.
// - Показ: адреса файлов несут билет (Р199). Билет канала мост берёт у ядра до перевода сообщений с
//   вложениями, а когда Fluxer продлевает адреса (`refresh-urls`), — заново: ядро проверяет, что
//   человек всё ещё видит канал.

import {blake3Hex} from '@app/kitsulan/files/Blake3';
import {hasFiles} from '@app/kitsulan/gateway/translate/Message';
import {fileExists, KitsunebiRefused, uploadInParts, uploadWhole} from '@app/kitsulan/files/KitsunebiUpload';
import {stripLargeVideo} from '@app/kitsulan/files/LargeFiles';
import SendMode from '@app/kitsulan/files/SendMode';
import {currentLargeAttachmentBytes} from '@app/kitsulan/instance/InstanceFiles';
import {encodeWebp} from '@app/kitsulan/files/Webp';
import {bytesOfHex} from '@app/kitsulan/rest/Convert';
import {
	type BridgeRequest,
	fluxerError,
	type Route,
	requireGateway,
	route,
} from '@app/kitsulan/rest/RestBridge';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {MessageAttachmentFlags} from '@fluxer/constants/src/ChannelConstants';
import type {AttachmentTicket} from '@kitsulan/files/src/AttachmentTickets';
import {
	attachmentNamespace,
	isPassParam,
	type KitsunebiFile,
	kitsunebiFileUrl,
	parseKitsunebiFile,
} from '@kitsulan/files/src/KitsunebiUrl';
import {webpEncoding} from '@kitsulan/files/src/metadata/Convertible';
import {FORMAT_HEAD_BYTES, hasMetadataFormat, stripMetadata} from '@kitsulan/files/src/metadata/StripMetadata';
import type {MessageInitShape} from '@bufbuild/protobuf';
import type {AttachmentRefSchema, Message} from '@kitsulan/proto/kitsulan/message/v1/message_pb';

type Body = Record<string, unknown>;

/** Канал с гильдией: так ядро и Kitsunebi знают неймспейс. */
export interface AttachmentChannel {
	readonly guildId: bigint;
	readonly channelId: bigint;
}

// --- Отправка ---

interface OutgoingFile {
	readonly file: Blob;
	readonly name: string;
	readonly sensitive: boolean;
	readonly spoiler: boolean;
	readonly description: string;
}

interface AttachmentMetadata {
	readonly id?: unknown;
	readonly filename?: unknown;
	readonly flags?: unknown;
	readonly description?: unknown;
}

/**
 * Тело multipart Fluxer: `payload_json` — то же, что JSON без файлов; `files[n]` — файлы, а
 * `attachments[i].id` — номер `n` файла: имя, которое человек мог поменять, флаг спойлера и
 * описание (Р212).
 */
export function readMultipart(request: BridgeRequest, form: FormData, nestedMessage = false): {body: Body; files: Array<OutgoingFile>} {
	let body: Body;
	try {
		const payload = form.get('payload_json');
		body = typeof payload === 'string' ? (JSON.parse(payload) as Body) : {};
	} catch {
		throw fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, 'Тело сообщения не JSON');
	}
	const metadata = new Map<string, AttachmentMetadata>();
	const attachments = nestedMessage ? (body.message as Body | undefined)?.attachments : body.attachments;
	if (Array.isArray(attachments)) {
		for (const entry of attachments as Array<AttachmentMetadata | null>) {
			if (entry != null) metadata.set(String(entry.id), entry);
		}
	}
	const files: Array<{index: number; file: OutgoingFile}> = [];
	for (const [key, value] of form.entries()) {
		const index = /^files\[(\d+)\]$/u.exec(key)?.[1];
		if (index === undefined || typeof value === 'string') continue;
		const entry = metadata.get(index);
		const name = typeof entry?.filename === 'string' && entry.filename !== '' ? entry.filename : value.name;
		const flags = typeof entry?.flags === 'number' ? entry.flags : 0;
		const description = typeof entry?.description === 'string' ? entry.description : '';
		files.push({
			index: Number(index),
			file: {
				file: value,
				name,
				sensitive: (flags & MessageAttachmentFlags.CONTAINS_EXPLICIT_MEDIA) !== 0,
				spoiler: (flags & MessageAttachmentFlags.IS_SPOILER) !== 0,
				description,
			},
		});
	}
	files.sort((a, b) => a.index - b.index);
	return {body, files: files.map((entry) => entry.file)};
}

const withExtension = (name: string, extension: string): string => `${name.replace(/\.[^./\\]*$/u, '')}.${extension}`;

/**
 * Файл «со сжатием» (Р213): JPEG, PNG и неподвижный HEIF — в WebP; не вышло (браузер не разбирает
 * HEIC, картинка слишком велика) или это анимация, WebP, видео — снимаются метаданные. Прочие форматы
 * не читаются целиком.
 */
async function compressed(entry: OutgoingFile, signal: AbortSignal | undefined): Promise<OutgoingFile> {
	const {file} = entry;
	// Большой файл целиком не читается: у видео чистятся только боксы метаданных (Ш6б).
	if (file.size > currentLargeAttachmentBytes()) return {...entry, file: await stripLargeVideo(file)};
	const head = new Uint8Array(await file.slice(0, FORMAT_HEAD_BYTES).arrayBuffer());
	if (!hasMetadataFormat(head)) return entry;
	const bytes = new Uint8Array(await file.arrayBuffer());
	const encoding = webpEncoding(bytes);
	if (encoding !== null) {
		try {
			const webp = await encodeWebp(file, encoding, signal);
			const blob = new Blob([webp as Uint8Array<ArrayBuffer>], {type: 'image/webp'});
			return {...entry, file: blob, name: withExtension(entry.name, 'webp')};
		} catch (error) {
			if (signal?.aborted) throw error;
			console.warn('[kitsulan] картинка не переведена в WebP — снимаю только метаданные', error);
		}
	}
	const stripped = stripMetadata(bytes);
	if (stripped === bytes) return entry;
	return {...entry, file: new Blob([stripped as Uint8Array<ArrayBuffer>], {type: file.type})};
}

function uploadError(request: BridgeRequest, error: unknown): unknown {
	if (!(error instanceof KitsunebiRefused)) return error;
	if (error.status === 413) {
		const code = APIErrorCodes.FILE_SIZE_TOO_LARGE;
		return fluxerError(request.method, request.path, 413, code, 'Файл больше предела сервера');
	}
	const code = APIErrorCodes.SERVICE_UNAVAILABLE;
	return fluxerError(request.method, request.path, 503, code, 'Хранилище файлов не приняло файл');
}

/**
 * Большой файл (Ш6б): BLAKE3 до загрузки — если такой файл в неймспейсе уже есть, он не грузится
 * второй раз (Р214); иначе — по частям, с продолжением после обрыва («tus 2.0», Р220).
 */
async function uploadLarge(
	request: BridgeRequest,
	channelId: bigint,
	file: Blob,
	report: (loaded: number) => void,
): Promise<{blake3: string}> {
	// Хеш — до паспорта: паспорт загрузки живёт 5 минут, а гигабайты хешируются не мгновенно.
	const hex = await blake3Hex(file, request.signal);
	const upload = await request.api.message.requestAttachmentUpload(
		{channelId, sizeBytes: BigInt(file.size)},
		{signal: request.signal},
	);
	if (await fileExists(upload.uploadUrl, hex, upload.passport, request.signal)) return {blake3: hex};
	return uploadInParts(upload.uploadUrl, upload.passport, file, report, request.signal);
}

/**
 * Загрузить файлы сообщения по одному; ход — общий по всем. Возвращает ссылки для `SendMessage`.
 * Файл без ссылки в сообщении Kitsunebi уберёт сам через сутки (Р205).
 */
export async function uploadFiles(
	request: BridgeRequest,
	channelId: bigint,
	files: ReadonlyArray<OutgoingFile>,
): Promise<Array<MessageInitShape<typeof AttachmentRefSchema>>> {
	// Режим — на всё сообщение, каким он был в миг отправки. Файлы готовятся по одному: перевод в WebP
	// держит пиксели картинки в памяти.
	const original = SendMode.original;
	const prepared: Array<OutgoingFile> = [];
	for (const entry of files) prepared.push(original ? entry : await compressed(entry, request.signal));
	const total = prepared.reduce((sum, entry) => sum + entry.file.size, 0);
	let done = 0;
	const report = (loaded: number) =>
		request.onProgress?.(new ProgressEvent('progress', {lengthComputable: total > 0, loaded: done + loaded, total}));
	const refs: Array<MessageInitShape<typeof AttachmentRefSchema>> = [];
	const large = currentLargeAttachmentBytes();
	for (const {file, name, spoiler, sensitive, description} of prepared) {
		const uploading =
			file.size > large
				? uploadLarge(request, channelId, file, report)
				: request.api.message
						.requestAttachmentUpload({channelId, sizeBytes: BigInt(file.size)}, {signal: request.signal})
						.then((upload) => uploadWhole(upload.uploadUrl, upload.passport, file, report, request.signal));
		const uploaded = await uploading.catch((error: unknown) => {
			throw uploadError(request, error);
		});
		done += file.size;
		report(0);
		refs.push({blake3: bytesOfHex(uploaded.blake3), fileName: name, spoiler, sensitive, description});
	}
	return refs;
}

// --- Билеты ---

/**
 * Билет канала: годный у сессии — сразу, иначе у ядра (один запрос на неймспейс на всю сессию —
 * его ждут и мост, и шлюз); ядро отказало — без билета.
 */
export function fetchTicket(request: BridgeRequest, channel: AttachmentChannel): Promise<AttachmentTicket | null> {
	return requireGateway(request).attachmentTickets.ensure(channel.guildId, channel.channelId);
}

/**
 * Билеты для сообщений с файлами — вложениями и картинками превью — до их перевода: иначе адреса
 * придут без билета и Fluxer сначала продлит их. Без файлов ядра не спрашивает.
 */
export async function ticketsFor(request: BridgeRequest, messages: ReadonlyArray<Message>): Promise<void> {
	if (request.gateway === null) return;
	const byNamespace = new Map<string, AttachmentChannel>();
	for (const message of messages) {
		if (!hasFiles(message)) continue;
		byNamespace.set(attachmentNamespace(message.guildId, message.channelId), message);
	}
	await Promise.all([...byNamespace.values()].map((channel) => fetchTicket(request, channel)));
}

export const ATTACHMENT_ROUTES: ReadonlyArray<Route> = [
	/**
	 * Продление адресов (`AttachmentUrlRefresher` Fluxer): по каналу из адреса — билет ядра, ядро
	 * проверяет доступ к каналу. Адрес чужого узла, без канала или не того неймспейса не продлевается.
	 */
	route('POST', '/attachments/refresh-urls', async (request) => {
		const gateway = requireGateway(request);
		const urls = (request.body as Body | null)?.attachment_urls;
		if (!Array.isArray(urls)) {
			throw fluxerError(request.method, request.path, 400, APIErrorCodes.INVALID_FORM_BODY, 'Нет списка адресов');
		}
		const filesUrl = gateway.attachmentTickets.filesUrl();
		const files = new Map<string, KitsunebiFile & {readonly channelId: bigint}>();
		const channels = new Map<bigint, Promise<AttachmentTicket | null>>();
		for (const url of urls) {
			if (typeof url !== 'string' || filesUrl === null) continue;
			const file = parseKitsunebiFile(url, filesUrl);
			if (file === null || file.channelId === null) continue;
			const guildId = gateway.guildOf(file.channelId);
			if (guildId === undefined) continue;
			files.set(url, {...file, channelId: file.channelId});
			if (!channels.has(file.channelId)) {
				channels.set(file.channelId, fetchTicket(request, {guildId, channelId: file.channelId}));
			}
		}
		const refreshed: Array<{original: string; refreshed: string}> = [];
		for (const [original, file] of files) {
			const ticket = await channels.get(file.channelId);
			if (ticket == null || ticket.blobUrl !== file.blobUrl) continue;
			const url = new URL(kitsunebiFileUrl(ticket.blobUrl, file.hex, file.channelId, ticket.pass));
			// Прочие параметры адреса (размер для Kitsunebi) остаются; старый пропуск — нет.
			for (const [key, value] of new URL(original).searchParams) {
				if (!url.searchParams.has(key) && !isPassParam(key)) url.searchParams.append(key, value);
			}
			refreshed.push({original, refreshed: url.toString()});
		}
		return {refreshed_urls: refreshed};
	}),
];
