// SPDX-License-Identifier: AGPL-3.0-or-later
// Сочетания вне фокуса в оболочке Tauri (Ш7в, Р271–Р273, Р275). С Tauri говорит только страница
// оболочки: на macOS скрипты Tauri во фреймы аккаунтов не внедряются. Окна присылают привязки, паузу и
// «голос подключён»; оболочка отдаёт их движку на Rust (клиент — место окна), а переходы «нажато /
// отпущено» пересылает окну. PTT получает окно, где голос подключён последним: остальные на паузе —
// у них только отпускания.

import type {FrameToShell, ShellToFrame} from '@app/kitsulan/shell/FrameProtocol';
import type {GlobalShortcutsStatus} from '@app/types/electron.d';
import {Channel, invoke} from '@tauri-apps/api/core';

/** Оболочка — приложение Tauri. */
export const nativeShell: boolean = typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;

type NativeEvent =
	| {
			readonly kind: 'shortcut';
			readonly slot: string;
			readonly action: string;
			readonly sourceId: string;
			readonly phase: 'press' | 'release';
	  }
	| {readonly kind: 'status'; readonly status: GlobalShortcutsStatus};

type Post = (slotId: string, message: ShellToFrame) => void;

class ShellShortcuts {
	private status: GlobalShortcutsStatus | null = null;
	private post: Post = () => {};
	/** Места, которые прислали привязки или подписались. */
	private readonly known = new Set<string>();
	/** Своя пауза окна (Fluxer ставит её, например, пока окно записывает сочетание). */
	private readonly paused = new Map<string, boolean>();
	/** Когда в окне подключился голос — порядковым номером. */
	private readonly voice = new Map<string, number>();
	private readonly sentPaused = new Map<string, boolean>();
	private readonly listeners = new Set<() => void>();
	private voiceSeq = 0;
	private started = false;

	start(post: Post): void {
		this.post = post;
		if (!nativeShell || this.started) return;
		this.started = true;
		const channel = new Channel<NativeEvent>();
		channel.onmessage = (event) => this.onNative(event);
		void invoke('shortcuts_listen', {channel});
	}

	/** Сообщение окна о сочетаниях; `true` — разобрано здесь. */
	receive(slotId: string, message: FrameToShell): boolean {
		switch (message.type) {
			case 'shortcuts-sync':
				this.known.add(slotId);
				void invoke('shortcuts_sync', {slot: slotId, payload: message.payload});
				this.applyPause();
				return true;
			case 'shortcuts-paused':
				this.paused.set(slotId, message.paused);
				this.applyPause();
				return true;
			case 'shortcuts-recheck':
				void invoke('shortcuts_recheck');
				return true;
			case 'voice':
				if (message.connected) this.voice.set(slotId, ++this.voiceSeq);
				else this.voice.delete(slotId);
				this.applyPause();
				return true;
			default:
				return false;
		}
	}

	/** Окно подписалось: статус — ему сразу. */
	ready(slotId: string): void {
		if (!nativeShell) return;
		this.known.add(slotId);
		if (this.status !== null) this.post(slotId, {type: 'shortcuts-status', status: this.status});
	}

	/** Остались только эти места: ушедшие снимаются — их нажатое отпускается. */
	retain(slotIds: ReadonlySet<string>): void {
		for (const slotId of [...this.known]) {
			if (slotIds.has(slotId)) continue;
			this.known.delete(slotId);
			this.paused.delete(slotId);
			this.voice.delete(slotId);
			this.sentPaused.delete(slotId);
			void invoke('shortcuts_drop', {slot: slotId});
		}
		this.applyPause();
	}

	openSettings(): void {
		void invoke('open_input_monitoring_settings');
	}

	/** Для полосы «Мониторинг ввода» (`useSyncExternalStore`). */
	readonly subscribe = (listener: () => void): (() => void) => {
		this.listeners.add(listener);
		return () => this.listeners.delete(listener);
	};

	readonly snapshot = (): GlobalShortcutsStatus | null => this.status;

	private onNative(event: NativeEvent): void {
		if (event.kind === 'shortcut') {
			const {action, sourceId, phase} = event;
			this.post(event.slot, {type: 'shortcut', event: {action, sourceId, phase}});
			return;
		}
		this.status = event.status;
		for (const slotId of this.known) this.post(slotId, {type: 'shortcuts-status', status: event.status});
		for (const listener of this.listeners) listener();
	}

	// Окно, где голос подключён последним (Р273).
	private target(): string | null {
		let best: string | null = null;
		let bestSeq = 0;
		for (const [slotId, seq] of this.voice) {
			if (seq > bestSeq) {
				best = slotId;
				bestSeq = seq;
			}
		}
		return best;
	}

	private applyPause(): void {
		if (!nativeShell) return;
		const target = this.target();
		for (const slotId of this.known) {
			const paused = (this.paused.get(slotId) ?? false) || slotId !== target;
			if (this.sentPaused.get(slotId) === paused) continue;
			this.sentPaused.set(slotId, paused);
			void invoke('shortcuts_set_paused', {slot: slotId, paused});
		}
	}
}

export default new ShellShortcuts();
