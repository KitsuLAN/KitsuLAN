// SPDX-License-Identifier: AGPL-3.0-or-later
// Переключатель режима отправки над лотком вложений (Р213), как флажок «Сжать» в Telegram: на всё
// сообщение, устройство помнит последний выбор.

import {Checkbox} from '@app/features/ui/checkbox/Checkbox';
import SendMode from '@app/kitsulan/files/SendMode';
import styles from '@app/kitsulan/files/SendModeSwitch.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

const ORIGINAL = msg`Send without compression`;
const ORIGINAL_HINT = msg`Files go as they are, with the location and camera data`;
const COMPRESSED_HINT = msg`Pictures become WebP; location and camera data are removed`;

const isMedia = (file: File): boolean => file.type.startsWith('image/') || file.type.startsWith('video/');

/** Только когда в лотке есть картинка или видео: прочие файлы уходят как есть в любом режиме. */
export const SendModeSwitch = observer(({files}: {files: ReadonlyArray<{readonly file: File}>}) => {
	const {i18n} = useLingui();
	if (!files.some(({file}) => isMedia(file))) return null;
	return (
		<div className={styles.row} data-flx="kitsulan.send-mode-switch">
			<Checkbox checked={SendMode.original} onChange={(original) => SendMode.setOriginal(original)} size="small">
				<span className={styles.label}>{i18n._(ORIGINAL)}</span>
			</Checkbox>
			<span className={styles.hint}>{i18n._(SendMode.original ? ORIGINAL_HINT : COMPRESSED_HINT)}</span>
		</div>
	);
});
