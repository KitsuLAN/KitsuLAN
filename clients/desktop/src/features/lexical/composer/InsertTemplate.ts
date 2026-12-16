// SPDX-License-Identifier: AGPL-3.0-or-later
import type {ComposerHandle} from '@app/features/lexical/composer/ComposerHandle';

// Состояние кнопки может отставать от редактора при восстановлении черновика.
export function insertTemplate(
	handle: Pick<ComposerHandle, 'getWireValue' | 'getDisplayValue' | 'insertTextAtCursor' | 'focus'> | null,
	text: string,
): void {
	if (!handle || handle.getWireValue() || handle.getDisplayValue()) return;
	handle.insertTextAtCursor(text);
	handle.focus();
}
