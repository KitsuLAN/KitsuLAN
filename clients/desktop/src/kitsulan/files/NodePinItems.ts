// SPDX-License-Identifier: AGPL-3.0-or-later
// Пункты меню большого вложения для администратора инстанса (Ш6г, Р229): закрепить копию на узле.

import {msg} from '@lingui/core/macro';

export const PIN_TO_NODE = msg({
	message: 'Pin on the node',
	comment: 'Menu item of a large attachment for the instance admin: the file node keeps a copy for good.',
});
export const UNPIN_FROM_NODE = msg({
	message: 'Unpin from the node',
	comment: 'Menu item of a pinned large attachment for the instance admin: its term on the file node applies again.',
});
export const NODE_PIN_FAILED = msg({
	message: 'Could not change the pin on the node',
	comment: 'Error toast when pinning or unpinning a large attachment on the file node failed.',
});
