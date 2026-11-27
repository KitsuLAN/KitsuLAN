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
// Раскладку окна применённой темы стор запоминает (`LayoutMemory`, Р166): с неё начинает следующий
// запуск — и заставка, и первый кадр, — пока библиотека тем не загружена и файл не разобран заново.

import ThemeLibrary from '@app/features/theme/state/ThemeLibrary';
import ThemeProfile from '@app/features/theme/state/ThemeProfile';
import ThemeSettingsState from '@app/features/theme_settings/state/ThemeSettingsState';
import {readDeltas, readThemeWindow, writeDeltas, writeThemeWindow} from '@app/kitsulan/layout/LayoutMemory';
import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument, LayoutProblem} from '@kitsulan/layout/src/LayoutTypes';
import {makeAutoObservable, observableRef, reaction, runInAction} from 'mobx';

const DEFAULT_LAYOUT = defaultLayout as LayoutDocument;
const REMEMBERED = readThemeWindow();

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
	/** До разбора — раскладка окна, которую тема дала в прошлый раз. */
	document: LayoutDocument = REMEMBERED === null ? DEFAULT_LAYOUT : {...DEFAULT_LAYOUT, window: REMEMBERED.window};
	/** Тема, чья раскладка действует; `null` — раскладка по умолчанию. */
	themeId: string | null = REMEMBERED?.themeId ?? null;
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

	/**
	 * Последняя включённая тема с раскладкой; выключатель CSS — никакой. Библиотека тем ещё не
	 * загружена — `undefined`: неизвестно, остаётся запомненная.
	 */
	get themeLayout(): ThemeLayoutSource | null | undefined {
		if (ThemeSettingsState.customCssOff) return null;
		if (!ThemeLibrary.isHydrated && !ThemeLibrary.loadFailed) return undefined;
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
		writeDeltas(next);
	}

	private async apply(source: ThemeLayoutSource | null | undefined): Promise<void> {
		if (source === undefined) return;
		const generation = ++this.generation;
		if (source === null) {
			runInAction(() => {
				this.document = DEFAULT_LAYOUT;
				this.themeId = null;
				this.problems = [];
				this.problemsThemeId = null;
			});
			writeThemeWindow(null);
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
		if (result.ok) writeThemeWindow({themeId: source.themeId, window: result.document.window});
	}
}

function sameSource(a: ThemeLayoutSource | null | undefined, b: ThemeLayoutSource | null | undefined): boolean {
	if (a === undefined || b === undefined || a === null || b === null) return a === b;
	return a.themeId === b.themeId && a.text === b.text;
}

export default new LayoutStore();
