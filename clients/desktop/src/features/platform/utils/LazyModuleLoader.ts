// SPDX-License-Identifier: AGPL-3.0-or-later

import {getProtectedSessionStorage} from '@app/features/platform/state/ProtectedWebStorage';

const DEFAULT_LAZY_MODULE_LOAD_ATTEMPTS = 3;
const DEFAULT_LAZY_MODULE_RETRY_DELAY_MS = 250;
const MAX_LAZY_MODULE_RETRY_DELAY_MS = 2000;

const RECOVERY_RELOAD_STORAGE_KEY = 'fluxer.lazyModuleRecoveryReload';
// KitsuLAN: перезагрузка-спасение — не чаще раза в 10 минут, а не раз на всю жизнь вкладки: новая сборка
// выходит не однажды, а от петли перезагрузок защищает и окно.
const RECOVERY_RELOAD_WINDOW_MS = 10 * 60_000;

let recoveryReloadUsed = false;

function errorText(error: unknown): string {
	if (error instanceof Error) {
		return `${error.name} ${error.message}`.toLowerCase();
	}
	return String(error).toLowerCase();
}

/**
 * KitsuLAN: старая страница и новая сборка (сервер разработки пересобрал клиент или выложили новую версию):
 * блок новой сборки зовёт модуль, фабрики которого в старом runtime нет, — Chrome «reading 'call'»,
 * Firefox «can't access property "call"», Safari «….call')»; повторная загрузка частично выполненного
 * модуля — «before initialization». Повтор тут не поможет — только перезагрузка страницы.
 */
export function isStaleBuildError(error: unknown): boolean {
	const text = errorText(error);
	return (
		text.includes("reading 'call'") ||
		text.includes('can\'t access property "call"') ||
		text.includes(".call')") ||
		text.includes('before initialization')
	);
}

export function isLazyModuleLoadError(error: unknown): boolean {
	const text = errorText(error);
	return (
		text.includes('chunkloaderror') ||
		text.includes('loading chunk') ||
		text.includes('loading css chunk') ||
		text.includes('failed to fetch dynamically imported module') ||
		text.includes('error loading dynamically imported module') ||
		text.includes('importing a module script failed') ||
		isStaleBuildError(error)
	);
}

export function isBrowserOffline(): boolean {
	return typeof navigator !== 'undefined' && navigator.onLine === false;
}

function readRecoveryReloadMark(): string | null | undefined {
	const storage = getProtectedSessionStorage();
	if (!storage) {
		return undefined;
	}
	try {
		return storage.getItem(RECOVERY_RELOAD_STORAGE_KEY);
	} catch {
		return undefined;
	}
}

function hasUsedRecoveryReload(): boolean {
	if (recoveryReloadUsed) {
		return true;
	}
	const mark = readRecoveryReloadMark();
	if (mark === undefined) {
		return true;
	}
	if (mark === null) {
		return false;
	}
	// KitsuLAN: отметка — время перезагрузки; старше окна — можно снова.
	const at = Number(mark);
	return !Number.isFinite(at) || Date.now() - at < RECOVERY_RELOAD_WINDOW_MS;
}

function markRecoveryReloadUsed(): boolean {
	recoveryReloadUsed = true;
	const storage = getProtectedSessionStorage();
	if (!storage) {
		return false;
	}
	try {
		storage.setItem(RECOVERY_RELOAD_STORAGE_KEY, String(Date.now()));
		return true;
	} catch {
		return false;
	}
}

export function canAttemptLazyModuleRecoveryReload(): boolean {
	if (typeof window === 'undefined') {
		return false;
	}
	if (isBrowserOffline()) {
		return false;
	}
	return !hasUsedRecoveryReload();
}

export function attemptLazyModuleRecoveryReload(): boolean {
	if (!canAttemptLazyModuleRecoveryReload()) {
		return false;
	}
	if (!markRecoveryReloadUsed()) {
		return false;
	}
	window.location.reload();
	return true;
}

function resolveRetryDelay(baseDelayMs: number, attempt: number): number {
	return Math.min(baseDelayMs * 2 ** (attempt - 1), MAX_LAZY_MODULE_RETRY_DELAY_MS);
}

function waitForRetryDelay(delayMs: number): Promise<void> {
	if (delayMs <= 0) {
		return Promise.resolve();
	}
	return new Promise((resolve) => {
		setTimeout(resolve, delayMs);
	});
}

export async function loadLazyModule<Module>(load: () => Promise<Module>): Promise<Module> {
	const attempts = DEFAULT_LAZY_MODULE_LOAD_ATTEMPTS;
	const baseRetryDelayMs = DEFAULT_LAZY_MODULE_RETRY_DELAY_MS;

	for (let attempt = 1; attempt <= attempts; attempt += 1) {
		try {
			return await load();
		} catch (error) {
			// KitsuLAN: блок не загрузился, и дело не в сети, — страница перезагружается сама (не чаще раза в
			// окно), а не ждёт, пока человек нажмёт «Повторить»; устаревшую сборку и повторять незачем.
			if (isStaleBuildError(error) || (attempt >= attempts && isLazyModuleLoadError(error))) {
				attemptLazyModuleRecoveryReload();
				throw error;
			}
			if (attempt >= attempts || !isLazyModuleLoadError(error) || isBrowserOffline()) {
				throw error;
			}
			await waitForRetryDelay(resolveRetryDelay(baseRetryDelayMs, attempt));
		}
	}

	throw new Error('Lazy module loader exhausted without a result');
}
