// SPDX-License-Identifier: AGPL-3.0-or-later

import '@app/app/BootShell.css';
// KitsuLAN: пустое окно по раскладке — заставка и скелет (Ш5.4в3, Р166).
import '@app/kitsulan/layout/WindowSkeleton.css';
import '@fluxer/fonts/css/fluxer-sans.css';
import '@fluxer/fonts/css/fluxer-mono.css';
import '@fluxer/fonts/css/variables.css';
import '@fluxer/fonts/css/locale-fallbacks.css';
import '@app/app/font-fallback.css';
import '@app/app/fonts/fallback/fallback-faces.css';
import '@app/app/globals.css';
import '@app/features/theme/styles/generated/color-system.css';
import '@app/features/theme/styles/generated/message-layout.css';
import '@app/features/theme/styles/preflight.css';
import {installPerfHook} from '@app/kitsulan/perf/PerfHook';
import {isShellWindow} from '@app/kitsulan/shell/FrameProtocol';

// KitsuLAN: крючок разбивки коммитов React для замеров (Р333) — до загрузки React; в обычной сборке пуст.
installPerfHook();

// KitsuLAN: верхнее окно вкладки — оболочка с колонкой инстансов, Fluxer живёт в её окнах по одному на
// аккаунт (Ш5.3д, Р109). Оболочка грузится отдельным куском и Fluxer не тянет.
if (isShellWindow() && location.pathname === '/directory/') {
	void import('@app/kitsulan/home/PartnerPage');
} else if (isShellWindow() && location.pathname === '/oauth2/authorize') {
	void import('@app/kitsulan/applications/ConsentPage');
} else if (isShellWindow()) {
	void import('@app/kitsulan/shell/ShellMain');
} else {
	void import(/* webpackMode: "eager" */ '@app/indexMain');
}
