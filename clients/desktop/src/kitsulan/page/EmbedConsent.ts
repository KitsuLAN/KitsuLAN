// SPDX-License-Identifier: AGPL-3.0-or-later
// Согласие на встроенные страницы главной и лобби (Ш5.4б, `docs/REVIEW_home_page.md` § 4.4, правило 3): человек
// нажал «Загрузить» — на этом устройстве страница этого блока с этого домена дальше грузится сама, пока
// он не нажмёт «Выгрузить». Ключ — инстанс, блок и домен: сменил администратор домен — снова вопрос.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {makeAutoObservable} from 'mobx';

const STORAGE_KEY = 'kitsulan.home.embedConsent.v1';
/** Старые согласия вытесняются: на устройстве их не копится без предела. */
const MAX_KEYS = 200;

function read(): ReadonlyArray<string> {
	try {
		const parsed: unknown = JSON.parse(getProtectedLocalStorage()?.getItem(STORAGE_KEY) ?? '[]');
		return Array.isArray(parsed) ? parsed.filter((key): key is string => typeof key === 'string') : [];
	} catch {
		return [];
	}
}

function write(keys: ReadonlyArray<string>): void {
	try {
		getProtectedLocalStorage()?.setItem(STORAGE_KEY, JSON.stringify(keys));
	} catch {
		// Хранилище закрыто (приватный режим): согласие живёт до перезагрузки.
	}
}

export function consentKey(instanceUrl: string, blockId: bigint, host: string): string {
	return `${new URL(instanceUrl).origin}|${blockId}|${host}`;
}

class EmbedConsent {
	private keys: ReadonlyArray<string> = read();

	constructor() {
		makeAutoObservable(this);
	}

	has(key: string): boolean {
		return this.keys.includes(key);
	}

	allow(key: string): void {
		if (this.has(key)) return;
		this.keys = [...this.keys, key].slice(-MAX_KEYS);
		write(this.keys);
	}

	forget(key: string): void {
		if (!this.has(key)) return;
		this.keys = this.keys.filter((known) => known !== key);
		write(this.keys);
	}
}

export default new EmbedConsent();
