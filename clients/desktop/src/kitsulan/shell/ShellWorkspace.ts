// SPDX-License-Identifier: AGPL-3.0-or-later
// Вкладки оболочки (Ш5.4г, Р180): правила — в `@kitsulan/workspace`, здесь — хранение на устройстве,
// связь с колонкой инстансов и сообщения окон. Видно окно места активной вкладки: выбор вкладки
// выбирает место колонки, выбор места в колонке показывает его вкладку. Счётчики вкладок — только в
// памяти, их присылают окна.

import type {FrameToShell, TabInfo} from '@app/kitsulan/shell/FrameProtocol';
import type {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import {
	activateTab,
	activeTab,
	closeChat,
	closePane,
	closeTab,
	EMPTY_WORKSPACE,
	focusSlot,
	frameNavigated,
	moveTab,
	openBeside,
	openTab,
	removeSlot,
	restoreWorkspace,
	setChatWeights,
	setLabel,
	setPaneWeights,
	showSlot,
	tabForDigit,
	type Workspace,
} from '@kitsulan/workspace/src/WorkspaceTabs';

const STORAGE_KEY = 'kitsulan.shell.workspace.v1';

/** Счётчики вкладки: упоминания и есть ли непрочитанное. */
export interface TabCounters {
	readonly mentions: number;
	readonly unread: boolean;
}

export interface WorkspaceSnapshot {
	readonly workspace: Workspace;
	/** `место адрес` → счётчики. */
	readonly counters: ReadonlyMap<string, TabCounters>;
}

export function countersKey(slotId: string, path: string): string {
	return `${slotId} ${path}`;
}

function load(slotIds: ReadonlySet<string>): Workspace {
	try {
		const raw = localStorage.getItem(STORAGE_KEY);
		return raw === null ? EMPTY_WORKSPACE : restoreWorkspace(JSON.parse(raw), slotIds);
	} catch {
		return EMPTY_WORKSPACE;
	}
}

function save(workspace: Workspace): void {
	try {
		localStorage.setItem(STORAGE_KEY, JSON.stringify(workspace));
	} catch {
		// Хранилище закрыто — вкладки живут до перезагрузки.
	}
}

type Listener = () => void;

export class ShellWorkspace {
	private snapshotValue: WorkspaceSnapshot;
	private readonly listeners = new Set<Listener>();
	/** Где окно каждого места сейчас — по его `route`. */
	private readonly routes = new Map<string, string>();

	/**
	 * `openedAt` — адрес, с которым открыли вкладку браузера: ссылка на канал или инвайт ведёт
	 * выбранное окно, как переход внутри него.
	 */
	constructor(
		private readonly slots: ShellSlots,
		openedAt: string,
	) {
		const state = slots.snapshot();
		let workspace = load(new Set(state.slots.map((slot) => slot.id)));
		// Выбранное место — то, что видно: у него должна быть активная вкладка.
		workspace = showSlot(workspace, state.activeId, openedAt, crypto.randomUUID());
		if (openedAt !== '/') workspace = frameNavigated(workspace, state.activeId, openedAt);
		this.snapshotValue = {workspace, counters: new Map()};
		save(workspace);
		slots.subscribe(this.followSlots);
	}

	readonly subscribe = (listener: Listener): (() => void) => {
		this.listeners.add(listener);
		return () => this.listeners.delete(listener);
	};

	readonly snapshot = (): WorkspaceSnapshot => this.snapshotValue;

	/** Где окно места сейчас; `null` — окно ещё не сообщило. */
	routeOf(slotId: string): string | null {
		return this.routes.get(slotId) ?? null;
	}

	/** Адрес, с которого окно места стартует: адрес его вкладки, иначе корень. */
	startPathOf(slotId: string): string {
		const {workspace} = this.snapshotValue;
		const tabId = workspace.frameTabs[slotId];
		return workspace.tabs.find((tab) => tab.id === tabId)?.path ?? '/';
	}

	activate(tabId: string): void {
		this.setWorkspace(activateTab(this.snapshotValue.workspace, tabId));
	}

	activateDigit(digit: number): void {
		const tab = tabForDigit(this.snapshotValue.workspace, digit);
		if (tab !== null) this.activate(tab.id);
	}

	close(tabId: string): void {
		this.setWorkspace(closeTab(this.snapshotValue.workspace, tabId));
	}

	move(tabId: string, index: number): void {
		this.setWorkspace(moveTab(this.snapshotValue.workspace, tabId, index));
	}

	/** «Открыть рядом»: место вкладки — панелью сплита (Р181). */
	openBeside(tabId: string, side: 'left' | 'right'): void {
		this.setWorkspace(openBeside(this.snapshotValue.workspace, tabId, side));
	}

	closePane(slotId: string): void {
		this.setWorkspace(closePane(this.snapshotValue.workspace, slotId));
	}

	/** Убрать чат рядом в окне места (вкладка остаётся, Р183). */
	closeChat(slotId: string, tabId: string): void {
		this.setWorkspace(closeChat(this.snapshotValue.workspace, slotId, tabId));
	}

	setPaneWeights(weights: ReadonlyArray<number>): void {
		this.setWorkspace(setPaneWeights(this.snapshotValue.workspace, weights));
	}

	/** Щелчок в окне или по шапке панели — фокус её месту. */
	focusSlot(slotId: string): void {
		this.setWorkspace(focusSlot(this.snapshotValue.workspace, slotId));
	}

	open(slotId: string, path: string, activate: boolean): void {
		this.setWorkspace(openTab(this.snapshotValue.workspace, {id: crypto.randomUUID(), slotId, path, activate}));
	}

	/** Сообщения окон о вкладках; остальное — колонке. */
	receive(slotId: string, message: FrameToShell): boolean {
		switch (message.type) {
			case 'route':
				this.routes.set(slotId, message.path);
				this.setWorkspace(frameNavigated(this.snapshotValue.workspace, slotId, message.path));
				return true;
			case 'tab-info':
				this.applyInfo(slotId, message.tabs);
				return true;
			case 'open-tab':
				this.open(slotId, message.path, message.activate);
				return true;
			case 'tab-key':
				this.activateDigit(message.digit);
				return true;
			case 'focused':
				this.focusSlot(slotId);
				return true;
			case 'chat-weights':
				this.setWorkspace(setChatWeights(this.snapshotValue.workspace, slotId, message.weights));
				return true;
			case 'close-chat': {
				const {workspace} = this.snapshotValue;
				const tab = (workspace.chats[slotId] ?? [])
					.map((chat) => workspace.tabs.find((candidate) => candidate.id === chat.tabId))
					.find((candidate) => candidate?.path === message.path);
				if (tab !== undefined) this.closeChat(slotId, tab.id);
				return true;
			}
			default:
				return false;
		}
	}

	private applyInfo(slotId: string, infos: ReadonlyArray<TabInfo>): void {
		let workspace = this.snapshotValue.workspace;
		const counters = new Map(this.snapshotValue.counters);
		for (const info of infos) {
			workspace = setLabel(workspace, slotId, info.path, {
				title: info.title,
				subtitle: info.subtitle,
				iconUrl: info.iconUrl,
			});
			counters.set(countersKey(slotId, info.path), {mentions: info.mentions, unread: info.unread});
		}
		this.set({workspace, counters});
	}

	/** Колонка — вторая сторона: выбранное место показывает свою вкладку, убранное — теряет вкладки. */
	private readonly followSlots = (): void => {
		const state = this.slots.snapshot();
		let workspace = this.snapshotValue.workspace;
		const present = new Set(state.slots.map((slot) => slot.id));
		for (const slotId of new Set(workspace.tabs.map((tab) => tab.slotId))) {
			if (!present.has(slotId)) {
				workspace = removeSlot(workspace, slotId);
				this.routes.delete(slotId);
			}
		}
		workspace = showSlot(workspace, state.activeId, this.routes.get(state.activeId) ?? '/', crypto.randomUUID());
		this.setWorkspace(workspace);
	};

	private setWorkspace(workspace: Workspace): void {
		this.set({...this.snapshotValue, workspace});
	}

	private set(next: WorkspaceSnapshot): void {
		if (next.workspace === this.snapshotValue.workspace && next.counters === this.snapshotValue.counters) return;
		if (next.workspace !== this.snapshotValue.workspace) save(next.workspace);
		this.snapshotValue = next;
		// Видно окно места активной вкладки.
		const tab = activeTab(next.workspace);
		if (tab !== null) this.slots.activate(tab.slotId);
		for (const listener of this.listeners) listener();
	}
}
