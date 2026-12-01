// SPDX-License-Identifier: AGPL-3.0-or-later
// «Скачать» у большого вложения (Р304): шов карточки файла и меню вложения. Большой файл узла качает
// загрузчик клиента — с проверкой каждой группы по адресу и продолжением после обрыва; остальное —
// как раньше, ссылкой.

import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import Downloads from '@app/kitsulan/downloads/Downloads';
import type {AttachmentLike} from '@app/kitsulan/files/SwarmPass';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

export const DOWNLOAD_STARTED = msg({
	message: 'Download started — see Downloads next to the settings button',
	comment: 'Toast after pressing Download on a large file: it is downloaded in the background, with a panel next to the settings button.',
});
export const DOWNLOAD_FAILED = msg({
	message: 'Could not start the download',
	comment: 'Error toast: a large file download could not start.',
});

/** Начать загрузку большого вложения; не большое или браузер не умеет — false: качать как раньше. */
export function downloadLarge(attachment: AttachmentLike, i18n: I18n): boolean {
	if (!Downloads.canDownload(attachment)) return false;
	Downloads.start(attachment)
		.then((outcome) => outcome === 'started' && ToastCommands.success(i18n._(DOWNLOAD_STARTED)))
		.catch((error: unknown) => {
			console.warn('[kitsulan] загрузка не началась', error);
			ToastCommands.error(i18n._(DOWNLOAD_FAILED));
		});
	return true;
}
