// SPDX-License-Identifier: AGPL-3.0-or-later
// Раскладка окна (Ш5.4в3, Р163): документ раскладки — по умолчанию из `@kitsulan/layout` (переведён в
// данные при сборке, Р163), позже — из темы (часть 4); сдвиги ширины, которые задал человек, — на
// этом устройстве, по id региона: тема свою ширину не теряет, сдвиг переживает смену темы.

import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument} from '@kitsulan/layout/src/LayoutTypes';
import {makeAutoObservable} from 'mobx';

const DELTAS_KEY = 'kitsulan.layout.deltas.v1';

function readDeltas(): Map<string, number> {
	try {
		const parsed: unknown = JSON.parse(localStorage.getItem(DELTAS_KEY) ?? '{}');
		if (typeof parsed !== 'object' || parsed === null) return new Map();
		return new Map(
			Object.entries(parsed).filter((entry): entry is [string, number] => typeof entry[1] === 'number'),
		);
	} catch {
		return new Map();
	}
}

class LayoutStore {
	document: LayoutDocument = defaultLayout as LayoutDocument;
	deltas: ReadonlyMap<string, number> = readDeltas();

	constructor() {
		makeAutoObservable(this, {document: false}, {autoBind: true});
	}

	setDelta(id: string, delta: number): void {
		const next = new Map(this.deltas);
		if (delta === 0) next.delete(id);
		else next.set(id, Math.round(delta));
		this.deltas = next;
		try {
			localStorage.setItem(DELTAS_KEY, JSON.stringify(Object.fromEntries(next)));
		} catch {
			// Хранилище закрыто: ширина живёт до перезагрузки.
		}
	}
}

export default new LayoutStore();
