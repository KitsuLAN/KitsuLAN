// SPDX-License-Identifier: AGPL-3.0-or-later
// Запуск оболочки в верхнем окне вкладки: без Fluxer, его хранилищ и ядра — они живут в окнах.

import {KitsulanShell} from '@app/kitsulan/shell/KitsulanShell';
import {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import {ShellTabSets} from '@app/kitsulan/shell/ShellTabSets';
import {ShellWorkspace} from '@app/kitsulan/shell/ShellWorkspace';
import {createRoot} from 'react-dom/client';

/** С какого адреса открылась вкладка браузера: ссылку на канал или инвайт получает выбранное окно. */
const OPENED_AT = `${location.pathname}${location.search}${location.hash}`;

const container = document.getElementById('root');
if (container !== null) {
	container.replaceChildren();
	const slots = new ShellSlots();
	const workspace = new ShellWorkspace(slots, OPENED_AT);
	const tabSets = new ShellTabSets(slots, workspace);
	createRoot(container).render(<KitsulanShell slots={slots} workspace={workspace} tabSets={tabSets} />);
}
