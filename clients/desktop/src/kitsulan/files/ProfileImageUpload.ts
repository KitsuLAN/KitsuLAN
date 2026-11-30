// SPDX-License-Identifier: AGPL-3.0-or-later
// Загрузка картинки в `kitsulan:instance` по паспорту ядра: аватар и баннер (Р22), картинки сообщества
// (Р282, Р289), значок и фон экрана входа (Р291). Ссылку на файл ставит ядро, когда его команда
// проверит картинку; здесь — только паспорт и сами байты.

import {uploadWhole} from '@app/kitsulan/files/KitsunebiUpload';
import {bytesOfHex} from '@app/kitsulan/rest/Convert';
import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

/** Kitsunebi не принял байты — паспорт был, отказа ядра нет. */
export class ProfileImageUploadFailed extends Error {}

/**
 * Загрузить картинку и отдать её BLAKE3. Отказ ядра в паспорте (размер, право) — `ConnectError` как
 * есть; сбой загрузки — `ProfileImageUploadFailed`. `guildId` — сообщество, чью картинку меняют
 * (Р282): право ядро проверит до загрузки.
 */
export async function uploadProfileImage(
	api: KitsulanApi,
	kind: ProfileImageKind,
	blob: Blob,
	options: {readonly signal?: AbortSignal; readonly guildId?: bigint} = {},
): Promise<Uint8Array> {
	const upload = await api.identity.requestProfileImageUpload(
		{kind, sizeBytes: BigInt(blob.size), guildId: options.guildId ?? 0n},
		{signal: options.signal},
	);
	const {blake3} = await uploadWhole(upload.uploadUrl, upload.passport, blob, () => {}, options.signal).catch(
		(cause: unknown) => {
			throw new ProfileImageUploadFailed('Kitsunebi не принял картинку', {cause});
		},
	);
	return bytesOfHex(blake3);
}
