// SPDX-License-Identifier: AGPL-3.0-or-later
// Вкладки оболочки (Ш5.4г, Р180): правила — в `@kitsulan/workspace`, здесь — хранение на устройстве,
// связь с колонкой инстансов и сообщения окон. Видно окно места активной вкладки: выбор вкладки
// выбирает место колонки, выбор места в колонке показывает его вкладку. Счётчики вкладок — только в
// памяти, их присылают окна. Чат в отдельном окне (Р185) держит окно аккаунта; оболочка говорит ему,
// какой, и просит поднять окно — щелчком по вкладке или Alt+цифрой.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import type {FrameToShell, TabInfo} from '@app/kitsulan/shell/FrameProtocol';
import type {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import {
	activateTab,
	activeTab,
	attachDetached,
	channelKey,
	closeChat,
	closePane,
	closeTab,
	detachedClosed,
	detachTab,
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
	type Tab,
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
		const raw = getProtectedLocalStorage()?.getItem(STORAGE_KEY) ?? null;
		return raw === null ? EMPTY_WORKSPACE : restoreWorkspace(JSON.parse(raw), slotIds);
	} catch {
		return EMPTY_WORKSPACE;
	}
}

function save(workspace: Workspace): void {
	try {
		getProtectedLocalStorage()?.setItem(STORAGE_KEY, JSON.stringify(workspace));
	} catch {
		// Хранилище закрыто — вкладки живут до перезагрузки.
	}
}

type Listener = () => void;

/** Вкладка канала `path` места — одна на канал. */
function tabOf(workspace: Workspace, slotId: string, path: string): Tab | undefined {
	const key = channelKey(path);
	return workspace.tabs.find((tab) => tab.slotId === slotId && channelKey(tab.path) === key);
}

/** Домашний адрес окна: на него встаёт окно, когда единственный чат уходит в отдельное окно. */
const FRAME_HOME = '/channels/@me';

export class ShellWorkspace {
	private snapshotValue: WorkspaceSnapshot;
	private readonly listeners = new Set<Listener>();
	/** Кто поднимает отдельное окно места: оболочка шлёт его окну `popout-raise`. */
	private readonly raiseListeners = new Set<(slotId: string) => void>();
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

	/** Просьбы поднять отдельное окно места; возвращает отписку. */
	onRaise(listener: (slotId: string) => void): () => void {
		this.raiseListeners.add(listener);
		return () => this.raiseListeners.delete(listener);
	}

	/** Вкладка, чей чат в отдельном окне, — её адрес по месту; `null` — у места такой нет. */
	detachedPathOf(slotId: string): string | null {
		const {workspace} = this.snapshotValue;
		const tab = workspace.tabs.find((candidate) => candidate.id === workspace.detached);
		return tab?.slotId === slotId ? tab.path : null;
	}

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

	/** Выбрать вкладку; вынесенную — поднять её окно (Р185). */
	activate(tabId: string): void {
		const {workspace} = this.snapshotValue;
		if (tabId === workspace.detached) {
			this.raise(tabId);
			return;
		}
		this.setWorkspace(activateTab(workspace, tabId));
	}

	/** «В отдельное окно» (Р187): окно одно — прежний чат возвращается во вкладку (Р186). */
	detach(tabId: string): void {
		this.setWorkspace(detachTab(this.snapshotValue.workspace, tabId));
	}

	/** «Вернуть» — чат снова на экране, его вкладка активная. */
	attachDetached(): void {
		this.setWorkspace(attachDetached(this.snapshotValue.workspace));
	}

	/** Вкладки целиком — из набора (Р190): у видимого места должна быть вкладка. */
	replace(next: Workspace): void {
		const {activeId} = this.slots.snapshot();
		const route = this.routes.get(activeId) ?? '/';
		this.setWorkspace(next.tabs.length > 0 ? next : showSlot(next, activeId, route, crypto.randomUUID()));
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
		const {workspace} = this.snapshotValue;
		const existing = tabOf(workspace, slotId, path);
		if (activate && existing !== undefined && existing.id === workspace.detached) {
			this.raise(existing.id);
			return;
		}
		this.setWorkspace(openTab(workspace, {id: crypto.randomUUID(), slotId, path, activate}));
	}

	private raise(tabId: string): void {
		const tab = this.snapshotValue.workspace.tabs.find((candidate) => candidate.id === tabId);
		if (tab !== undefined) for (const listener of this.raiseListeners) listener(tab.slotId);
	}

	/** «Открыть рядом» из меню канала в окне места: вкладка канала (нет — открывается в фоне) — рядом. */
	private openBesidePath(slotId: string, path: string): void {
		const workspace = openTab(this.snapshotValue.workspace, {id: crypto.randomUUID(), slotId, path, activate: false});
		const tab = tabOf(workspace, slotId, path);
		if (tab !== undefined) this.setWorkspace(openBeside(workspace, tab.id, 'right'));
	}

	/**
	 * «В отдельное окно» из меню канала в окне места: вкладка канала (нет — открывается в фоне)
	 * уходит в отдельное окно. Показать без неё нечего — окно места встаёт на свой домашний адрес.
	 */
	private openPopout(slotId: string, path: string): void {
		const open = (workspace: Workspace, at: string) =>
			openTab(workspace, {id: crypto.randomUUID(), slotId, path: at, activate: false});
		let workspace = open(this.snapshotValue.workspace, path);
		const tab = tabOf(workspace, slotId, path);
		if (tab === undefined) return;
		if (workspace.tabs.length === 1) workspace = open(workspace, FRAME_HOME);
		this.setWorkspace(detachTab(workspace, tab.id));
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
			case 'open-beside':
				this.openBesidePath(slotId, message.path);
				return true;
			case 'open-popout':
				this.openPopout(slotId, message.path);
				return true;
			// Отчёт об окне, которое уже заменили, — не о нынешнем: сверка по адресу.
			case 'popout-closed':
				if (this.detachedPathOf(slotId) === message.path) this.setWorkspace(detachedClosed(this.snapshotValue.workspace));
				return true;
			case 'popout-restore':
				if (this.detachedPathOf(slotId) === message.path) this.attachDetached();
				return true;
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
