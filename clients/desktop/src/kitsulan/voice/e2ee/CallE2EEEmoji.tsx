// SPDX-License-Identifier: AGPL-3.0-or-later
// Сверка зашифрованного звонка (Ш7д, Р324): 4 эмодзи последнего блока журнала в панели голоса. У всех
// участников они одинаковые, если никто — и сервер тоже — не подменил ключ; новый участник или уход —
// новый ключ и новые эмодзи.

import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import styles from '@app/kitsulan/voice/e2ee/CallE2EEEmoji.module.css';
import {CallE2EE} from '@app/kitsulan/voice/e2ee/CallE2EE';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {LockSimpleIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observer} from 'mobx-react-lite';

const VERIFY_HINT_DESCRIPTOR = msg({
	message:
		'This call is end-to-end encrypted. Compare these emoji with the other participants: if everyone sees the same ones, nobody, not even the server, can listen in.',
	comment:
		'Tooltip over the four emoji in the voice panel of an end-to-end encrypted call (KitsuLAN). The emoji are a fingerprint of the current call key; they change when someone joins or leaves.',
});
const VERIFYING_DESCRIPTOR = msg({
	message: 'Checking the encryption key…',
	comment:
		'Voice panel of an end-to-end encrypted call (KitsuLAN) while the participants exchange the data that produces the four verification emoji.',
});

/**
 * Где показать (на телефоне панели голоса нет): `panel` — строкой в панели голоса, `floating` — поверх
 * экрана звонка над кнопками, `header` — в шапке экрана звонка.
 */
export const CallE2EEEmoji = observer(function CallE2EEEmoji({
	place = 'panel',
}: {
	place?: 'panel' | 'floating' | 'header';
}) {
	const {i18n} = useLingui();
	if (!CallE2EE.encrypted) return null;
	const emoji = CallE2EE.emoji;
	return (
		<Tooltip text={i18n._(VERIFY_HINT_DESCRIPTOR)} position="top" data-flx="kitsulan.voice.call-e2ee-emoji.tooltip">
			<div
				className={clsx(
					styles.row,
					place === 'floating' && styles.floating,
					place === 'header' && styles.header,
					emoji === null && styles.pending,
				)}
				role="status"
				data-flx="kitsulan.voice.call-e2ee-emoji.row"
			>
				<LockSimpleIcon
					weight="fill"
					size={14}
					className={styles.lock}
					aria-hidden
					data-flx="kitsulan.voice.call-e2ee-emoji.lock"
				/>
				{emoji === null ? (
					<span data-flx="kitsulan.voice.call-e2ee-emoji.verifying">{i18n._(VERIFYING_DESCRIPTOR)}</span>
				) : (
					<span className={styles.emoji} data-flx="kitsulan.voice.call-e2ee-emoji.emoji">
						{emoji.join('')}
					</span>
				)}
			</div>
		</Tooltip>
	);
});
