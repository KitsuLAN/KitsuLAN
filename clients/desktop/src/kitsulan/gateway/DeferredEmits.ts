// SPDX-License-Identifier: AGPL-3.0-or-later

import {flushBootHydration} from '@app/features/boot_state/BootHydration';
import {afterBootReveal, isBootRevealHeld} from '@app/features/boot_state/BootReveal';
import {
	DISPATCH_FLUSH_DELAY_MS,
	DISPATCH_IDLE_RETRY_TIMEOUT_MS,
	DISPATCH_IDLE_TIMEOUT_MS,
	isCriticalGatewayDispatch,
	selectGatewayDispatchFlushMode,
	shouldRetryIdleWait,
	shouldSkipIdleWait,
} from '@app/features/gateway/transport/GatewayDispatchScheduling';
import {
	MAX_DEFERRED_GATEWAY_EMIT_BYTES,
	MAX_DEFERRED_GATEWAY_EMITS,
} from '@app/features/gateway/transport/GatewaySocket';

export interface DeferredEmitsHost {
	/** Показан ли восстановленный из снимка экран (`Initialization.isStale`). */
	showsRestoredView(): boolean;
	/** Очередь переполнилась, пока ждала показа экрана: сессию начать заново. */
	overflow(): void;
	error(message: string, error: unknown): void;
}

/**
 * Очередь событий сокета для Fluxer — по его же расписанию (`GatewaySocket.emitDeferred`):
 * смена состояния, READY и RESUMED — сразу, прочие события — пачкой, когда браузер свободен;
 * пока восстановленный экран держит показ, всё ждёт его.
 */
export class DeferredEmits {
	private queue: Array<() => void> = [];
	private bytes = 0;
	private timeoutId: number | null = null;
	private idleId: number | null = null;
	private cancelReveal: (() => void) | null = null;
	private critical = false;

	constructor(private readonly host: DeferredEmitsHost) {}

	/** `dispatchType` — тип события Fluxer; null — не событие, а смена состояния сокета. */
	push(byteSize: number, dispatchType: string | null, run: () => void): void {
		if (this.queue.length >= MAX_DEFERRED_GATEWAY_EMITS || this.bytes + byteSize > MAX_DEFERRED_GATEWAY_EMIT_BYTES) {
			if (this.cancelReveal !== null) {
				this.discard();
				this.host.overflow();
				return;
			}
			this.flush();
		}
		this.queue.push(run);
		this.bytes += byteSize;
		if (isCriticalGatewayDispatch(dispatchType)) this.critical = true;
		if (selectGatewayDispatchFlushMode(dispatchType) === 'immediate') {
			this.clearScheduled();
			this.flush();
			return;
		}
		if (this.timeoutId !== null || this.idleId !== null) return;
		this.timeoutId = window.setTimeout(() => {
			this.timeoutId = null;
			if (typeof document !== 'undefined' && document.visibilityState === 'hidden') {
				this.flush();
				return;
			}
			this.flushWhenIdle();
		}, DISPATCH_FLUSH_DELAY_MS);
	}

	flush(): void {
		this.clearScheduled();
		if (this.host.showsRestoredView() && isBootRevealHeld()) {
			this.cancelReveal ??= afterBootReveal(() => {
				this.cancelReveal = null;
				this.flush();
			});
			return;
		}
		this.cancelReveal?.();
		this.cancelReveal = null;
		if (this.host.showsRestoredView()) flushBootHydration();
		this.critical = false;
		const queue = this.queue;
		this.queue = [];
		this.bytes = 0;
		for (const run of queue) {
			try {
				run();
			} catch (error) {
				this.host.error('Обработчик события шлюза упал', error);
			}
		}
	}

	discard(): void {
		this.cancelReveal?.();
		this.cancelReveal = null;
		this.clearScheduled();
		this.critical = false;
		this.queue = [];
		this.bytes = 0;
	}

	private flushWhenIdle(): void {
		if (shouldSkipIdleWait(this.critical, typeof window.requestIdleCallback === 'function')) {
			this.flush();
			return;
		}
		this.idleId = window.requestIdleCallback(
			(deadline) => {
				this.idleId = null;
				if (!shouldRetryIdleWait(deadline.didTimeout, deadline.timeRemaining())) {
					this.flush();
					return;
				}
				this.idleId = window.requestIdleCallback(
					() => {
						this.idleId = null;
						this.flush();
					},
					{timeout: DISPATCH_IDLE_RETRY_TIMEOUT_MS},
				);
			},
			{timeout: DISPATCH_IDLE_TIMEOUT_MS},
		);
	}

	private clearScheduled(): void {
		if (this.timeoutId !== null) {
			clearTimeout(this.timeoutId);
			this.timeoutId = null;
		}
		if (this.idleId !== null && typeof window.cancelIdleCallback === 'function') {
			window.cancelIdleCallback(this.idleId);
		}
		this.idleId = null;
	}
}
