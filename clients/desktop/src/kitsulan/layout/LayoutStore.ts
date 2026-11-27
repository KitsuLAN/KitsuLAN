// SPDX-License-Identifier: AGPL-3.0-or-later
// Раскладка окна (Ш5.4в3, Р163, Р165, Р175):
// - раскладка по умолчанию — из `@kitsulan/layout` (переведена в данные при сборке, Р163);
// - тема может принести свою (файл `.kdl` у темы библиотеки). Действует раскладка последней
//   включённой темы, которая её несёт, — как CSS, где поздняя перекрывает раннюю;
// - разборщик KDL грузится лениво, только для такой темы;
// - ошибка не применяется: остаётся прежняя раскладка, а ошибки с местом видны в настройках тем;
// - выключатель пользовательского CSS Fluxer выключает и раскладку темы.
// Сдвиги ширины, которые задал человек, — на этом устройстве, по id региона: тема свою ширину не
// теряет, сдвиг переживает смену темы.

import ThemeLibrary from '@app/features/theme/state/ThemeLibrary';
import ThemeProfile from '@app/features/theme/state/ThemeProfile';
import ThemeSettingsState from '@app/features/theme_settings/state/ThemeSettingsState';
import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument, LayoutProblem} from '@kitsulan/layout/src/LayoutTypes';
import {makeAutoObservable, observableRef, reaction, runInAction} from 'mobx';

const DELTAS_KEY = 'kitsulan.layout.deltas.v1';
const DEFAULT_LAYOUT = defaultLayout as LayoutDocument;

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

/** Раскладка, которую несёт включённая тема. */
interface ThemeLayoutSource {
	readonly themeId: string;
	readonly text: string;
}

/** Разбор файла раскладки — разборщик KDL в отдельном куске сборки. */
export async function parseLayoutText(text: string) {
	const {parseLayout} = await import('@kitsulan/layout/src/ParseLayout');
	return parseLayout(text);
}

class LayoutStore {
	document: LayoutDocument = DEFAULT_LAYOUT;
	/** Тема, чья раскладка действует; `null` — раскладка по умолчанию. */
	themeId: string | null = null;
	/** Замечания к раскладке действующей темы — ошибки (она не применена) и предупреждения. */
	problems: ReadonlyArray<LayoutProblem> = [];
	problemsThemeId: string | null = null;
	deltas: ReadonlyMap<string, number> = readDeltas();
	/** Номер последнего разбора: запоздавший разбор старого текста не перекрывает новый. */
	private generation = 0;

	constructor() {
		makeAutoObservable<LayoutStore, 'generation'>(
			this,
			{document: observableRef, problems: observableRef, generation: false},
			{autoBind: true},
		);
		reaction(() => this.themeLayout, this.apply, {fireImmediately: true, equals: sameSource});
	}

	/** Последняя включённая тема с раскладкой; выключатель CSS — никакой. */
	get themeLayout(): ThemeLayoutSource | null {
		if (ThemeSettingsState.customCssOff) return null;
		const byId = new Map(ThemeLibrary.themes.map((theme) => [theme.id, theme]));
		for (const id of [...ThemeProfile.enabledThemeIds].reverse()) {
			const text = byId.get(id)?.layout;
			if (text !== undefined && text.trim() !== '') return {themeId: id, text};
		}
		return null;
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

	private async apply(source: ThemeLayoutSource | null): Promise<void> {
		const generation = ++this.generation;
		if (source === null) {
			runInAction(() => {
				this.document = DEFAULT_LAYOUT;
				this.themeId = null;
				this.problems = [];
				this.problemsThemeId = null;
			});
			return;
		}
		const result = await parseLayoutText(source.text);
		if (generation !== this.generation) return;
		runInAction(() => {
			this.problems = result.problems;
			this.problemsThemeId = source.themeId;
			// Ошибка — прежняя раскладка остаётся (Р163).
			if (result.ok) {
				this.document = result.document;
				this.themeId = source.themeId;
			}
		});
	}
}

function sameSource(a: ThemeLayoutSource | null, b: ThemeLayoutSource | null): boolean {
	return a?.themeId === b?.themeId && a?.text === b?.text;
}

export default new LayoutStore();
