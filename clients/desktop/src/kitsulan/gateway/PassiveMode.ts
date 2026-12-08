// SPDX-License-Identifier: AGPL-3.0-or-later
// Экономия трафика (Р367): пассивный режим шлюза — сервер шлёт полностью только каналы на виду, о
// прочих — где что изменилось (`ChannelHeads`), — и необязательное только по запросу. Выбор — «Выкл»,
// «Вкл» или «Авто» (по умолчанию). Его помнит устройство, а не аккаунт: телефону на мобильном интернете
// и компьютеру дома нужно разное; окна аккаунтов оболочки — одного адреса и видят выбор друг друга.
// «Авто» пока смотрит на просьбу браузера экономить (`navigator.connection.saveData`, только Chromium);
// сигналы системы — шаг 7 Р367.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {makeAutoObservable} from 'mobx';

export type TrafficChoice = 'off' | 'on' | 'auto';

const STORAGE_KEY = 'kitsulan.traffic.saving';

interface ConnectionLike {
	readonly saveData?: boolean;
	addEventListener?(type: 'change', listener: () => void): void;
}

function connection(): ConnectionLike | null {
	if (typeof navigator === 'undefined') return null;
	return (navigator as Navigator & {connection?: ConnectionLike}).connection ?? null;
}

function readChoice(): TrafficChoice {
	try {
		const stored = getProtectedLocalStorage()?.getItem(STORAGE_KEY);
		return stored === 'on' || stored === 'off' ? stored : 'auto';
	} catch {
		return 'auto';
	}
}

class PassiveMode {
	choice: TrafficChoice = readChoice();
	/** Браузер просит экономить трафик. */
	saveData = connection()?.saveData === true;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
		connection()?.addEventListener?.('change', this.readSaveData);
		if (typeof window !== 'undefined') {
			window.addEventListener('storage', (event) => {
				if (event.key === STORAGE_KEY) this.readStored();
			});
		}
	}

	/** Режим действует сейчас. */
	get on(): boolean {
		return this.choice === 'on' || (this.choice === 'auto' && this.saveData);
	}

	choose(choice: TrafficChoice): void {
		this.choice = choice;
		try {
			getProtectedLocalStorage()?.setItem(STORAGE_KEY, choice);
		} catch {
			// Хранилище закрыто (приватный режим): выбор живёт до перезагрузки.
		}
	}

	/** Значок в панели пользователя: явно противоположное тому, что действует. */
	toggle(): void {
		this.choose(this.on ? 'off' : 'on');
	}

	/** Сборка замеров (`__kitsulanPerf.passive`): явно включить или выключить. */
	set(on: boolean): void {
		this.choose(on ? 'on' : 'off');
	}

	private readSaveData(): void {
		this.saveData = connection()?.saveData === true;
	}

	/** Выбор сменили в другом окне того же адреса. */
	private readStored(): void {
		this.choice = readChoice();
	}
}

export default new PassiveMode();
