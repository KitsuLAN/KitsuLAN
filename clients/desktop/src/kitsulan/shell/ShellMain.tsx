// SPDX-License-Identifier: AGPL-3.0-or-later
// Запуск оболочки в верхнем окне вкладки: без Fluxer, его хранилищ и ядра — они живут в окнах.

import {KitsulanShell} from '@app/kitsulan/shell/KitsulanShell';
import {ShellSlots} from '@app/kitsulan/shell/ShellSlots';
import {createRoot} from 'react-dom/client';

const container = document.getElementById('root');
if (container !== null) {
	container.replaceChildren();
	createRoot(container).render(<KitsulanShell slots={new ShellSlots()} />);
}
