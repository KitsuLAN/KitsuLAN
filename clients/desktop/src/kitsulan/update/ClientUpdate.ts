// SPDX-License-Identifier: AGPL-3.0-or-later
// Новая сборка веб-клиента на сервере (Р279): ядро называет свою сборку в `Synced.client_build` и шлёт
// `ClientUpdate`, когда её выложили. Своя сборка — `KITSULAN_CLIENT_BUILD` (сервер разработки — `dev`, ему
// ядро не указ). Для обновлений учитывается только сервер, с которого открыта страница: клиент — его сборка; другие
// серверы в оболочке раздают свои.
//
// Обычное обновление — полоса с кнопкой и перезагрузка сама, когда страница не на виду и человек не в
// голосе (при экономии трафика — только полоса, Р367); срочное (`kitsulan-admin clients-update --now`) —
// через 10 секунд, с отсчётом в полосе. Сама — не больше раза на сборку: не взялась — остаётся полоса.
// В оболочке Tauri клиент лежит внутри приложения: перезагрузка ничего не даст — полоса просит обновить
// приложение.

import {getProtectedSessionStorage} from '@app/features/platform/state/ProtectedWebStorage';
import VoiceRuntime from '@app/features/voice/engine/VoiceRuntime';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import type {ClientUpdate as ClientUpdateEvent} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {makeAutoObservable, runInAction} from 'mobx';

const URGENT_DELAY_S = 10;
const RELOADED_KEY = 'kitsulan.clientUpdate.reloadedFor';

const ownBuild = import.meta.env.KITSULAN_CLIENT_BUILD ?? 'dev';

/** Клиент — внутри приложения Tauri (окно или фрейм аккаунта): перезагрузка вернёт ту же сборку. */
function insideTauri(): boolean {
	try {
		return '__TAURI_INTERNALS__' in (window.top ?? window);
	} catch {
		return false;
	}
}

function reloadedFor(): string | null {
	try {
		return getProtectedSessionStorage()?.getItem(RELOADED_KEY) ?? null;
	} catch {
		return null;
	}
}

class ClientUpdate {
	/** Сборка на сервере страницы; пусто — не знаем. */
	expected = '';
	urgent = false;
	/** Срочное: секунд до перезагрузки; нет — `null`. */
	countdown: number | null = null;
	readonly inApp = insideTauri();
	// Команда без смены версии действует один раз. Внешний сервер управляет
	// только своим фреймом, а не всей оболочкой с остальными аккаунтами.
	private reloadScope: 'page' | 'frame' | null = null;
	private timer: ReturnType<typeof setInterval> | null = null;
	private watching = false;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	/** На сервере другая сборка, чем у страницы. */
	get outdated(): boolean {
		return ownBuild !== 'dev' && this.expected !== '' && this.expected !== ownBuild;
	}

	/** Сокет сервера страницы: `Synced`. Остальные серверы — мимо. */
	observeSynced(build: string, pageServer: boolean): void {
		if (!pageServer) return;
		this.expected = build;
		this.act();
	}

	get forced(): boolean {
		return this.reloadScope !== null;
	}

	get showBanner(): boolean {
		return this.forced || this.outdated;
	}

	applyEvent(event: ClientUpdateEvent, pageServer: boolean): void {
		if (event.forceReload) {
			this.reloadScope = pageServer ? 'page' : 'frame';
			this.startCountdown();
			return;
		}
		if (!pageServer) return;
		this.expected = event.build;
		this.urgent = this.urgent || event.urgent;
		this.act();
	}

	/** Перезагрузить сейчас (кнопка полосы). */
	reload(): void {
		if (this.timer !== null) clearInterval(this.timer);
		this.timer = null;
		if (this.forced) {
			const target = this.reloadScope === 'page' ? window.top ?? window : window;
			target.location.reload();
			return;
		}
		try {
			getProtectedSessionStorage()?.setItem(RELOADED_KEY, this.expected);
		} catch {}
		// Вся страница: в оболочке фреймы аккаунтов — того же адреса и той же сборки.
		(window.top ?? window).location.reload();
	}

	private act(): void {
		if (this.forced || !this.outdated || this.inApp || reloadedFor() === this.expected) return;
		if (this.urgent) {
			this.startCountdown();
			return;
		}
		if (!this.watching) {
			this.watching = true;
			document.addEventListener('visibilitychange', this.reloadIfAway);
		}
		this.reloadIfAway();
	}

	// Обычное: страница не на виду и человек не в голосе — никого не прервёт. При экономии трафика (Р367) —
	// только полоса: бандл заново — по кнопке.
	private reloadIfAway(): void {
		if (this.countdown !== null || !this.outdated || PassiveMode.on || document.visibilityState !== 'hidden' || VoiceRuntime.connected) return;
		this.reload();
	}

	private startCountdown(): void {
		if (this.timer !== null) return;
		const deadline = Date.now() + URGENT_DELAY_S * 1000;
		this.countdown = URGENT_DELAY_S;
		this.timer = setInterval(() => {
			runInAction(() => {
				this.countdown = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
			});
			if (this.countdown === 0) this.reload();
		}, 1000);
	}
}

export default new ClientUpdate();
