// SPDX-License-Identifier: AGPL-3.0-or-later
// Режим отправки файлов (Р213): «со сжатием» — картинки становятся WebP, с остальных снимаются
// метаданные; «оригинал» — файлы байт в байт. Выбор — на всё сообщение, устройство помнит последний.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {makeAutoObservable} from 'mobx';

const STORAGE_KEY = 'kitsulan.send.original-files';

function read(): boolean {
	try {
		return getProtectedLocalStorage()?.getItem(STORAGE_KEY) === '1';
	} catch {
		return false;
	}
}

class SendMode {
	/** Отправлять как есть; по умолчанию — со сжатием. */
	original = read();

	constructor() {
		makeAutoObservable(this);
	}

	setOriginal(original: boolean): void {
		this.original = original;
		try {
			getProtectedLocalStorage()?.setItem(STORAGE_KEY, original ? '1' : '0');
		} catch {
			// Хранилище закрыто (приватный режим): выбор живёт до перезагрузки.
		}
	}
}

export default new SendMode();
