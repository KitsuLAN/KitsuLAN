// SPDX-License-Identifier: AGPL-3.0-or-later
// Пассивный режим шлюза (Р367): сервер шлёт полностью только каналы на виду, о прочих — где что
// изменилось (`ChannelHeads`). Пока режим включают только из кода и в сборке замеров
// (`__kitsulanPerf.passive`); настройка и значок — шаг 5 Р367. По умолчанию выключен.

import {makeAutoObservable} from 'mobx';

class PassiveMode {
	on = false;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	set(on: boolean): void {
		this.on = on;
	}
}

export default new PassiveMode();
