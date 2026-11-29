// SPDX-License-Identifier: AGPL-3.0-or-later
// Наборы вкладок оболочки (Ш5.4г, Р182, Р190–Р194): правила — в `@kitsulan/workspace/src/TabSets`,
// здесь — хранение на устройстве и связь с вкладками и колонкой. Набор в работе сохраняется при каждом
// изменении вкладок и при входе в аккаунт (у вкладки появляется аккаунт); переключение меняет вкладки
// целиком, и отдельное окно закрывается (Р193). Файл и аккаунт на ядре — тот же формат (Р192): окно
// аккаунта присылает, что лежит в аккаунте, и записывает туда по просьбе.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import type {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import type {ShellWorkspace} from '@app/kitsulan/shell/ShellWorkspace';
import {
	type Accounts,
	checkName,
	deleteSet,
	exportSets,
	type ImportResult,
	importSets,
	leaveSet,
	materialize,
	type NameCheck,
	NO_TAB_SETS,
	openSet,
	parseSets,
	renameSet,
	restoreTabSets,
	type SetsChange,
	saveAs,
	stepSet,
	syncActive,
	type TabSet,
	type TabSets,
} from '@kitsulan/workspace/src/TabSets';

const STORAGE_KEY = 'kitsulan.shell.tab-sets.v1';

function load(): TabSets {
	try {
		const raw = getProtectedLocalStorage()?.getItem(STORAGE_KEY) ?? null;
		return raw === null ? NO_TAB_SETS : restoreTabSets(JSON.parse(raw));
	} catch {
		return NO_TAB_SETS;
	}
}

function save(state: TabSets): void {
	try {
		getProtectedLocalStorage()?.setItem(STORAGE_KEY, JSON.stringify(state));
	} catch {
		// Хранилище закрыто — наборы живут до перезагрузки.
	}
}

export interface TabSetsSnapshot {
	readonly state: TabSets;
	/** Место → наборы, которые лежат в его аккаунте; места без них нет. */
	readonly inAccounts: ReadonlyMap<string, ReadonlyArray<TabSet>>;
}

type Listener = () => void;

export class ShellTabSets {
	private value: TabSetsSnapshot = {state: load(), inAccounts: new Map()};
	private readonly listeners = new Set<Listener>();

	constructor(
		private readonly slots: ShellSlots,
		private readonly workspace: ShellWorkspace,
	) {
		workspace.subscribe(this.follow);
		slots.subscribe(this.follow);
	}

	readonly subscribe = (listener: Listener): (() => void) => {
		this.listeners.add(listener);
		return () => this.listeners.delete(listener);
	};

	readonly snapshot = (): TabSetsSnapshot => this.value;

	check(name: string, renaming: number | null = null): NameCheck {
		return checkName(this.value.state, name, renaming);
	}

	/** «Сохранить вкладки как набор…»: новый набор — в работе. */
	saveAs(name: string): void {
		this.setState(saveAs(this.value.state, this.tabs(), name, this.accounts()));
	}

	open(index: number): void {
		this.apply(openSet(this.value.state, index, this.tabs(), this.accounts()));
	}

	/** Ctrl+Alt+→ и ← (Р194). */
	step(step: 1 | -1): void {
		const index = stepSet(this.value.state, step);
		if (index !== null) this.open(index);
	}

	leave(): void {
		this.apply(leaveSet(this.value.state, this.accounts()));
	}

	rename(index: number, name: string): void {
		this.setState(renameSet(this.value.state, index, name));
	}

	remove(index: number): void {
		this.setState(deleteSet(this.value.state, index));
	}

	/** Наборы файлом — тот же формат, что в аккаунте. */
	exportText(): string {
		return exportSets(this.value.state.sets);
	}

	/** Наборы из файла; не наш формат — `null`. */
	importText(text: string): ImportResult | null {
		const sets = parseSets(text);
		return sets === null ? null : this.importSets(sets);
	}

	/** Наборы из аккаунта места — те, что прислало его окно. */
	importFromAccount(slotId: string): ImportResult | null {
		const sets = this.value.inAccounts.get(slotId);
		return sets === undefined ? null : this.importSets(sets);
	}

	/** Что записать в аккаунт: наборы устройства. Записывает окно места (`store-tab-sets`). */
	accountPayload(): string {
		return exportSets(this.value.state.sets);
	}

	/** Окно места сообщило, что лежит в его аккаунте. */
	accountReported(slotId: string, json: string | null): void {
		const sets = json === null ? null : parseSets(json);
		const inAccounts = new Map(this.value.inAccounts);
		if (sets === null || sets.length === 0) inAccounts.delete(slotId);
		else inAccounts.set(slotId, sets);
		this.set({...this.value, inAccounts});
	}

	private importSets(sets: ReadonlyArray<TabSet>): ImportResult {
		const result = importSets(this.value.state, sets);
		this.setState(result.state);
		// Заменён набор в работе — его вкладки показываются заново.
		const active = result.state.active;
		if (result.reopen && active !== null) this.workspace.replace(materialize(result.state.sets[active], this.accounts()));
		return result;
	}

	private tabs() {
		return this.workspace.snapshot().workspace;
	}

	private accounts(): Accounts {
		const {slots} = this.slots.snapshot();
		return {
			accountOf: (slotId) => slots.find((slot) => slot.id === slotId)?.accountKey ?? null,
			slotOf: (account) => slots.find((slot) => slot.accountKey === account)?.id ?? null,
			slotIds: new Set(slots.map((slot) => slot.id)),
			newId: () => crypto.randomUUID(),
		};
	}

	/** Сначала наборы, потом вкладки: изменение вкладок сохранит уже новый набор в работе. */
	private apply(change: SetsChange): void {
		this.setState(change.state);
		if (change.workspace !== null) this.workspace.replace(change.workspace);
	}

	/** Набор в работе — вкладки сейчас (Р190). */
	private readonly follow = (): void => {
		this.setState(syncActive(this.value.state, this.tabs(), this.accounts()));
	};

	private setState(state: TabSets): void {
		if (state !== this.value.state) this.set({...this.value, state});
	}

	private set(next: TabSetsSnapshot): void {
		if (next.state !== this.value.state) save(next.state);
		this.value = next;
		for (const listener of this.listeners) listener();
	}
}
