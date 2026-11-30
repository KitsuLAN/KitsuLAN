// SPDX-License-Identifier: AGPL-3.0-or-later
// Картинки в `kitsulan:instance` из форм Fluxer: аватар и баннер профиля (Р22), значок сообщества
// (Р282). Fluxer шлёт картинку data URL в теле запроса; мост грузит её в Kitsunebi по паспорту ядра и
// отдаёт команде ядра BLAKE3. Ссылку на файл ставит ядро, когда команда проверит картинку.

import {uploadWhole} from '@app/kitsulan/files/KitsunebiUpload';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import type {BridgeRequest} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import type {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

/** Картинка от Fluxer — data URL (после окна обрезки); байты — без `fetch`: его ограничивает CSP. */
function dataUrlBlob(value: string): Blob | null {
	const match = /^data:([^;,]+)?(;base64)?,(.*)$/s.exec(value);
	if (match === null) return null;
	const [, mime = 'application/octet-stream', base64, payload = ''] = match;
	const text = base64 ? atob(payload) : decodeURIComponent(payload);
	const bytes = Uint8Array.from(text, (char) => char.charCodeAt(0));
	return new Blob([bytes], {type: mime});
}

const bytesOfHex = (value: string): Uint8Array =>
	Uint8Array.from(value.match(/../g) ?? [], (pair) => Number.parseInt(pair, 16));

/**
 * Картинка из поля `field` тела запроса: `null` — убрать (пустые байты); data URL — загрузить и отдать
 * BLAKE3; поля нет — `undefined`. `guildId` — сообщество, чей значок меняют (Р282): право ядро проверит
 * до загрузки; `0n` — значок нового сообщества.
 */
export async function imageField(
	request: BridgeRequest,
	field: string,
	kind: ProfileImageKind,
	guildId = 0n,
): Promise<Uint8Array | undefined> {
	const value = ((request.body ?? {}) as Readonly<Record<string, unknown>>)[field];
	if (value === undefined) return undefined;
	if (value === null) return new Uint8Array();
	const blob = typeof value === 'string' ? dataUrlBlob(value) : null;
	if (blob === null) throw invalidField(request, field, 'Неверная картинка');
	const upload = await request.api.identity
		.requestProfileImageUpload({kind, sizeBytes: BigInt(blob.size), guildId}, {signal: request.signal})
		.catch((error: unknown) => {
			throw imageError(request, error, field);
		});
	const {blake3} = await uploadWhole(upload.uploadUrl, upload.passport, blob, () => {}, request.signal).catch(
		() => {
			throw invalidField(request, field, 'Не удалось загрузить картинку');
		},
	);
	return bytesOfHex(blake3);
}

/**
 * Отказ ядра у картинки → ошибка у поля `field` формы Fluxer: `INVALID_ARGUMENT` у одного из полей ядра
 * `coreFields` (без них — у любого: так отвечает паспорт загрузки). Остальное — как есть.
 */
export function imageError(
	request: BridgeRequest,
	error: unknown,
	field: string,
	coreFields?: ReadonlyArray<string>,
): unknown {
	if (!(error instanceof ConnectError) || error.code !== Code.InvalidArgument) return error;
	const violation = kitsulanError(error)?.fieldViolations[0];
	if (coreFields !== undefined && !coreFields.includes(violation?.field ?? '')) return error;
	return invalidField(request, field, violation?.description || error.rawMessage);
}
