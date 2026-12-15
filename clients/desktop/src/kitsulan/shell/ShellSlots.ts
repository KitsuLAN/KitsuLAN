// SPDX-License-Identifier: AGPL-3.0-or-later
// Колонка инстансов оболочки (Р108): места окон, их порядок, выбранное, свёрнута ли колонка и вид —
// колонкой или списком под домиком (Р167). Всё, кроме счётчиков, хранится на устройстве; счётчики —
// только в памяти, их присылают сами окна.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import type {FrameToShell, Presentation} from '@app/kitsulan/shell/FrameProtocol';

/** Место в колонке: одно окно Fluxer, один аккаунт на одном инстансе. */
export interface Slot {
	readonly id: string;
	/** Аккаунт окна; `null` — в окне ещё никто не вошёл. */
	readonly accountKey: string | null;
	readonly instanceUrl: string | null;
	readonly instanceName: string | null;
	readonly iconUrl: string | null;
	readonly userName: string | null;
	readonly mentions: number;
	readonly unread: boolean;
	/** Сколько раз месту меняли сервер (`setInstance`): окно места пересоздаётся. Не хранится. */
	readonly revision: number;
}

export interface ShellState {
	readonly slots: ReadonlyArray<Slot>;
	readonly activeId: string;
	/** Колонка свёрнута в полоску у края: окно Fluxer занимает всю ширину. */
	readonly collapsed: boolean;
	/** На ПК — колонкой или списком под домиком; на узком экране — всегда списком (Р167). */
	readonly presentation: Presentation;
}

const STORAGE_KEY = 'kitsulan.shell.slots';

type StoredSlot = Pick<Slot, 'id' | 'accountKey' | 'instanceUrl' | 'instanceName' | 'iconUrl' | 'userName'>;

interface Stored {
	readonly slots: ReadonlyArray<StoredSlot>;
	readonly activeId: string;
	readonly collapsed?: boolean;
	readonly presentation?: Presentation;
}

function newSlot(): Slot {
	return {
		id: crypto.randomUUID(),
		accountKey: null,
		instanceUrl: null,
		instanceName: null,
		iconUrl: null,
		userName: null,
		mentions: 0,
		unread: false,
		revision: 0,
	};
}

/**
 * Аккаунт, с которым вкладка Fluxer работала до оболочки (`AuthSessionStorageKey.ActiveAccountKey`):
 * первое окно колонки продолжает его, а не просит войти заново.
 */
const FLUXER_ACTIVE_ACCOUNT_KEY = 'fluxer:auth:active-account-key';

// Хранилище недоступно (приватное окно, запрет сайта) — колонка живёт в памяти до перезагрузки.
function load(): ShellState {
	try {
		const raw = getProtectedLocalStorage()?.getItem(STORAGE_KEY) ?? null;
		if (raw !== null) {
			const stored = JSON.parse(raw) as Stored;
			const slots = stored.slots.map((slot) => ({...slot, mentions: 0, unread: false, revision: 0}));
			if (slots.length > 0) {
				const activeId = slots.some((slot) => slot.id === stored.activeId) ? stored.activeId : slots[0].id;
				return {
					slots,
					activeId,
					collapsed: stored.collapsed === true,
					presentation: stored.presentation === 'list' ? 'list' : 'column',
				};
			}
		}
	} catch {}
	let accountKey: string | null = null;
	try {
		accountKey = getProtectedLocalStorage()?.getItem(FLUXER_ACTIVE_ACCOUNT_KEY) || null;
	} catch {}
	const first = {...newSlot(), accountKey};
	return {slots: [first], activeId: first.id, collapsed: false, presentation: 'column'};
}

function save(state: ShellState): void {
	const stored: Stored = {
		activeId: state.activeId,
		collapsed: state.collapsed,
		presentation: state.presentation,
		slots: state.slots.map(({id, accountKey, instanceUrl, instanceName, iconUrl, userName}) => ({
			id,
			accountKey,
			instanceUrl,
			instanceName,
			iconUrl,
			userName,
		})),
	};
	try {
		getProtectedLocalStorage()?.setItem(STORAGE_KEY, JSON.stringify(stored));
	} catch {}
}

type Listener = () => void;

/** Состояние колонки для `useSyncExternalStore`: неизменяемые снимки, подписка без MobX. */
export class ShellSlots {
	private state: ShellState = load();
	private readonly listeners = new Set<Listener>();

	readonly subscribe = (listener: Listener): (() => void) => {
		this.listeners.add(listener);
		return () => this.listeners.delete(listener);
	};

	readonly snapshot = (): ShellState => this.state;

	activate(id: string): void {
		if (id === this.state.activeId || !this.state.slots.some((slot) => slot.id === id)) return;
		this.set({...this.state, activeId: id});
	}

	setPresentation(presentation: Presentation): void {
		if (presentation !== this.state.presentation) this.set({...this.state, presentation});
	}

	setCollapsed(collapsed: boolean): void {
		if (collapsed !== this.state.collapsed) this.set({...this.state, collapsed});
	}

	/** Соседнее место по кругу. */
	cycle(step: 1 | -1): void {
		const {slots, activeId} = this.state;
		const index = slots.findIndex((slot) => slot.id === activeId);
		this.activate(slots[(index + step + slots.length) % slots.length].id);
	}

	/** Новое окно для входа в инстанс по адресу `instanceUrl`; сразу выбрано. */
	add(instanceUrl: string, accountKey: string | null = null): void {
		const slot = {...newSlot(), instanceUrl, accountKey};
		this.set({...this.state, slots: [...this.state.slots, slot], activeId: slot.id});
	}

	/**
	 * Сервер места (Р330): первый адрес в приложении Tauri или «Сменить сервер» на экране входа. Окно
	 * места создаётся заново — уже для этого сервера.
	 */
	setInstance(id: string, instanceUrl: string): void {
		const slot = this.state.slots.find((candidate) => candidate.id === id);
		if (slot === undefined) return;
		this.update(id, {
			instanceUrl,
			accountKey: null,
			instanceName: null,
			iconUrl: null,
			userName: null,
			mentions: 0,
			unread: false,
			revision: slot.revision + 1,
		});
	}

	/** Убрать окно из колонки (аккаунт в его хранилище остаётся до выхода). Последнее не убирается. */
	remove(id: string): void {
		const slots = this.state.slots.filter((slot) => slot.id !== id);
		if (slots.length === 0 || slots.length === this.state.slots.length) return;
		const activeId = id === this.state.activeId ? slots[0].id : this.state.activeId;
		this.set({...this.state, slots, activeId});
	}

	/** Переставить место `id` на позицию `index` (перетаскивание). */
	move(id: string, index: number): void {
		const slots = [...this.state.slots];
		const from = slots.findIndex((slot) => slot.id === id);
		if (from < 0) return;
		const [slot] = slots.splice(from, 1);
		slots.splice(Math.max(0, Math.min(index, slots.length)), 0, slot);
		this.set({...this.state, slots});
	}

	/** Сообщение окна этого места. */
	receive(id: string, message: FrameToShell): void {
		switch (message.type) {
			case 'identity':
				this.update(id, {
					accountKey: message.accountKey,
					instanceUrl: message.instanceUrl,
					instanceName: message.instanceName,
					iconUrl: message.iconUrl,
					userName: message.userName,
				});
				return;
			case 'signed-out':
				this.update(id, {accountKey: null, userName: null, mentions: 0, unread: false});
				return;
			case 'counters':
				this.update(id, {mentions: message.mentions, unread: message.unread});
				return;
			case 'show':
				this.activate(id);
				return;
			case 'cycle':
				this.cycle(message.step);
				return;
			case 'activate':
				if (this.state.slots.some((slot) => slot.id === message.slotId)) this.activate(message.slotId);
				return;
			case 'presentation':
				this.setPresentation(message.presentation);
				return;
		}
	}

	private update(id: string, patch: Partial<Slot>): void {
		const slots = this.state.slots.map((slot) => (slot.id === id ? {...slot, ...patch} : slot));
		this.set({...this.state, slots});
	}

	private set(next: ShellState): void {
		const persisted = (state: ShellState) =>
			JSON.stringify([
				state.activeId,
				state.collapsed,
				state.slots.map((s) => [s.id, s.accountKey, s.instanceUrl, s.instanceName, s.iconUrl, s.userName]),
			]);
		if (persisted(next) !== persisted(this.state)) save(next);
		this.state = next;
		for (const listener of this.listeners) listener();
	}
}
