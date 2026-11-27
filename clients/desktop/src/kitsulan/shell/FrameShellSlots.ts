// SPDX-License-Identifier: AGPL-3.0-or-later
// Места колонки оболочки глазами окна (Р167): список инстансов под домиком рисует окно, а места и вид
// знает оболочка — она присылает их сообщением `slots`. Вне оболочки списка нет.

import type {Presentation, ShellToFrame, SlotSummary} from '@app/kitsulan/shell/FrameProtocol';
import {makeAutoObservable} from 'mobx';

type SlotsMessage = Extract<ShellToFrame, {type: 'slots'}>;

class FrameShellSlots {
	slots: ReadonlyArray<SlotSummary> = [];
	activeId = '';
	presentation: Presentation = 'column';
	/** Колонки нет — стрелка списка под домиком видна. */
	listMode = false;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	apply(message: SlotsMessage): void {
		this.slots = message.slots;
		this.activeId = message.activeId;
		this.presentation = message.presentation;
		this.listMode = message.listMode;
	}
}

export default new FrameShellSlots();
