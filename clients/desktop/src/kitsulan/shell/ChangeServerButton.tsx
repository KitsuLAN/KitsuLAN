// SPDX-License-Identifier: AGPL-3.0-or-later
// «Сменить сервер» на экранах входа окна оболочки (Р330): вход, регистрация, «не удалось связаться с
// сервером». Адрес спрашивает оболочка (`InstanceChooser`), окно места создаётся заново для нового
// сервера. Вне оболочки (отдельная страница) кнопки нет — сервер там адрес страницы.

import {Button, ButtonVariant} from '@app/features/ui/button/Button';
import styles from '@app/kitsulan/shell/ChangeServerButton.module.css';
import {inShellFrame, postToShell} from '@app/kitsulan/shell/FrameLink';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import type {ReactElement} from 'react';

const CHANGE_SERVER_DESCRIPTOR = msg({
	message: 'Change server',
	comment:
		'Button under the sign-in, registration and connection error screens (KitsuLAN): asks for the address of another server to sign in to.',
});

export function ChangeServerButton(): ReactElement | null {
	const {i18n} = useLingui();
	if (!inShellFrame()) return null;
	return (
		<div className={styles.anchor}>
			<Button
				variant={ButtonVariant.SECONDARY}
				onClick={() => postToShell({type: 'change-instance'})}
				data-flx="kitsulan.shell.change-server-button"
			>
				{i18n._(CHANGE_SERVER_DESCRIPTOR)}
			</Button>
		</div>
	);
}
