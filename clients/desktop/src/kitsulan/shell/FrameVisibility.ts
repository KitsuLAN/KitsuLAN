// SPDX-License-Identifier: AGPL-3.0-or-later
// Видно ли окно аккаунта (Ш5.4б): оболочка сообщает, выбрано ли оно в колонке (`visibility`). Скрытое
// окно работает дальше (Р109), но выгружает тяжёлое чужое — встроенные страницы главной (Р64).

import {inShellFrame} from '@app/kitsulan/shell/FrameLink';
import {makeAutoObservable} from 'mobx';

class FrameVisibility {
	/** Вне оболочки окно видно всегда; в оболочке — скрыто, пока она не ответила на `ready`. */
	visible = !inShellFrame();

	constructor() {
		makeAutoObservable(this);
	}

	set(visible: boolean): void {
		this.visible = visible;
	}
}

export default new FrameVisibility();
