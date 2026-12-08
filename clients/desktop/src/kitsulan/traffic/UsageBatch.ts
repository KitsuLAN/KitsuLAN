// SPDX-License-Identifier: AGPL-3.0-or-later
// Статистика использования при экономии трафика (Р367, шаг 5): частые каналы меняются при каждом
// переходе, частота эмодзи, стикеров, мемов и упоминаний — при каждом выборе, и каждый раз Fluxer шлёт
// синхронизируемые настройки целиком (`PATCH /users/@me/settings`). В режиме, пока изменилась только
// статистика, отправка ждёт: раз в 10 минут, со сменой любой другой настройки, при скрытии или закрытии
// окна и при выходе из режима. Что не ушло до закрытия, Fluxer хранит локально и отправит при запуске.
// Вместе со статистикой полей пикеров ждут их избранное и свёрнутые разделы — у других устройств, здесь
// они действуют сразу.

import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import {reaction} from 'mobx';

const USAGE_FIELDS: ReadonlySet<string> = new Set([
	'channelFrecency',
	'mentionFrecency',
	'emojiPicker',
	'stickerPicker',
	'memesPicker',
]);
const BATCH_MS = 10 * 60_000;

let timer: ReturnType<typeof setTimeout> | null = null;
let pending: (() => void) | null = null;
let releasing = false;
let watching = false;

function cancel(): void {
	if (timer !== null) clearTimeout(timer);
	timer = null;
	pending = null;
}

/** Отправить накопленное сейчас. */
function release(): void {
	const run = pending;
	cancel();
	if (run === null) return;
	releasing = true;
	try {
		run();
	} finally {
		releasing = false;
	}
}

function watch(): void {
	if (watching || typeof document === 'undefined') return;
	watching = true;
	document.addEventListener('visibilitychange', () => {
		if (document.visibilityState === 'hidden') release();
	});
	window.addEventListener('pagehide', release);
	reaction(
		() => PassiveMode.on,
		(on) => {
			if (!on) release();
		},
	);
}

/**
 * Отложить отправку синхронизируемых настроек: режим действует и изменилась только статистика
 * использования. `true` — отложено, `flush` позовут позже; `false` — отправлять как обычно.
 */
export function holdUsageSync(changed: ReadonlyArray<string>, flush: () => void): boolean {
	if (releasing || !PassiveMode.on || changed.length === 0 || !changed.every((field) => USAGE_FIELDS.has(field))) {
		cancel();
		return false;
	}
	watch();
	pending = flush;
	if (timer === null) timer = setTimeout(release, BATCH_MS);
	return true;
}
