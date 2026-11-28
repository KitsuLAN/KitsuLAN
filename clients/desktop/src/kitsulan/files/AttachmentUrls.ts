// SPDX-License-Identifier: AGPL-3.0-or-later
// Адреса вложений для продления адресов Fluxer (`AttachmentCdnUrl.ts`, Ш6а): файл Kitsunebi своего
// узла — «свой» адрес вложения; его подпись — билет `passport`, срок подписи — `exp` билета. Адрес без
// билета (сообщение пришло раньше билета) считается истёкшим: Fluxer продлит его через мост.

import {currentFilesUrl} from '@app/kitsulan/instance/InstanceFiles';
import {
	type KitsunebiFile,
	PASSPORT_PARAM,
	parseKitsunebiFile,
	passportExpiresAtMs,
} from '@kitsulan/files/src/KitsunebiUrl';

export {PASSPORT_PARAM};

/** Файл узла Kitsunebi текущего инстанса; другой адрес — null. */
export function ownKitsunebiFile(url: string): KitsunebiFile | null {
	const filesUrl = currentFilesUrl();
	return filesUrl === null ? null : parseKitsunebiFile(url, filesUrl);
}

export interface KitsunebiSignature {
	readonly expiresAtMs: number;
	/** Поля подписи для адреса (`passport=…`); билета нет — null. */
	readonly fields: string | null;
}

/** Подпись адреса Kitsunebi; адрес не Kitsunebi — undefined. */
export function kitsunebiSignature(url: string): KitsunebiSignature | undefined {
	const file = ownKitsunebiFile(url);
	if (file === null) return undefined;
	const expiresAtMs = file.passport === null ? null : passportExpiresAtMs(file.passport);
	if (expiresAtMs === null) return {expiresAtMs: 0, fields: null};
	return {expiresAtMs, fields: `${PASSPORT_PARAM}=${file.passport}`};
}
