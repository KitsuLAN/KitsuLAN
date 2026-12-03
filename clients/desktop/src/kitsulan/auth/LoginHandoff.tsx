// SPDX-License-Identifier: AGPL-3.0-or-later
// Вход с другого устройства (Ш5.5, Р29): что показывает новое устройство вместо «входа через браузер»
// Fluxer — QR со ссылкой на подтверждение и подсказку. Подтверждает устройство, где вход уже есть:
// камерой по QR (страница подтверждения веб-клиента) или вводом кода (`LoginHandoffApproveButton`).

import {Routes} from '@app/app/Routes';
import {SettingsTabSection} from '@app/features/app/components/dialogs/shared/SettingsTabLayout';
import type {BrowserLoginHandoffSession} from '@app/features/auth/flow/browser_handoff/BrowserLoginHandoffTransport';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import {Button, ButtonVariant} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {QRCodeCanvas} from '@app/features/ui/components/QRCodeCanvas';
import {CopyLinkField} from '@app/kitsulan/auth/CopyLinkField';
import {codeLink} from '@app/kitsulan/links/ShortLinks';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import type {ReactElement} from 'react';

export {loginHandoffOnly} from '@app/kitsulan/auth/LoginHandoffMessages';

const SCAN_OR_TYPE_DESCRIPTOR = msg({
	message:
		'On a device where you are already signed in to {instanceName}, scan this QR code with the camera, or open {signInAddress} there and enter the code.',
	comment:
		'Explanation above the QR code and the code on the device that wants to sign in. instanceName is the server name. signInAddress is the web address of the approval page, such as chat.example.com/login?handoff=1.',
});

export function LoginHandoffHint({
	instanceName,
	signInAddress,
}: {
	instanceName: string;
	signInAddress: string;
}): ReactElement {
	const {i18n} = useLingui();
	return <>{i18n._(SCAN_OR_TYPE_DESCRIPTOR, {instanceName, signInAddress})}</>;
}

const LINK_LABEL_DESCRIPTOR = msg({
	message: 'Or open this link on that device:',
	comment:
		'Label above a read-only field with a link and a Copy button next to it. The link opens the page that approves the sign-in, with the code already filled in.',
});

// Короткая ссылка `/d/<код>` (Р340): ядро переадресует на `/login?handoff=1&code=…` своего адреса — QR
// меньше, ссылку проще переслать.
const handoffUrl = (session: BrowserLoginHandoffSession): string =>
	codeLink(session.target.webAppEndpoint, session.code);

/** QR со ссылкой на страницу подтверждения с кодом: камера телефона открывает её в браузере. */
export function LoginHandoffQr({session}: {session: BrowserLoginHandoffSession}): ReactElement {
	return <QRCodeCanvas data={handoffUrl(session)} size={160} data-flx="kitsulan.auth.login-handoff.qr" />;
}

/** Та же ссылка, что в QR, — полем с кнопкой «Скопировать»: переслать её на устройство без камеры. */
export function LoginHandoffLink({session}: {session: BrowserLoginHandoffSession}): ReactElement {
	const {i18n} = useLingui();
	return <CopyLinkField label={i18n._(LINK_LABEL_DESCRIPTOR)} link={handoffUrl(session)} />;
}

const APPROVE_TITLE_DESCRIPTOR = msg({
	message: 'Sign in on another device',
	comment:
		'Section title in the Devices settings: approve a sign-in on a new device that shows a code or a QR code.',
});
const APPROVE_TEXT_DESCRIPTOR = msg({
	message:
		'If a new device shows a sign-in code, enter it here: you will see which device asks, and choose whether to let it in.',
	comment: 'Description of the section in the Devices settings that approves a sign-in on a new device.',
});
const ENTER_CODE_DESCRIPTOR = msg({
	message: 'Enter a code',
	comment: 'Button in the Devices settings that opens the page where the user types the code shown by a new device.',
});

/**
 * Подтвердить вход на новом устройстве — с этого (раздел «Устройства»): страница подтверждения Fluxer
 * (`/login?handoff=1`), где выбирают учётную запись и вводят код.
 */
export function LoginHandoffApproveSection(): ReactElement {
	const {i18n} = useLingui();
	const open = () => {
		ModalCommands.popAll();
		RouterUtils.transitionTo(`${Routes.LOGIN}?handoff=1`);
	};
	return (
		<SettingsTabSection
			title={i18n._(APPROVE_TITLE_DESCRIPTOR)}
			description={i18n._(APPROVE_TEXT_DESCRIPTOR)}
			data-flx="kitsulan.auth.login-handoff.approve-section"
		>
			<Button variant={ButtonVariant.SECONDARY} onClick={open} data-flx="kitsulan.auth.login-handoff.enter-code">
				{i18n._(ENTER_CODE_DESCRIPTOR)}
			</Button>
		</SettingsTabSection>
	);
}
