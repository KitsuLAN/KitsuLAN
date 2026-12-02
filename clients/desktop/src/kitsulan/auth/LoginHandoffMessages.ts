// SPDX-License-Identifier: AGPL-3.0-or-later
// Вход с другого устройства (Ш5.5): строки и признак — отдельно от экрана, их берут описания Fluxer.

import {isElectron} from '@app/features/ui/utils/ElectronRuntime';
import {msg} from '@lingui/core/macro';

/** Без Electron (оболочка Tauri, браузер) вход «через браузер» Fluxer — это вход с другого устройства. */
export const loginHandoffOnly = (): boolean => !isElectron();

export const WHERE_THE_CODE_IS_DESCRIPTOR = msg({
	message:
		'On the device you are signing in to, select "Sign in from another device" and enter the code it shows here. Only enter a code from a device you control.',
	comment:
		'Explains where the code comes from, on the page where it is typed (KitsuLAN). "Sign in from another device" is the label of the button on the sign-in page and must match its translation exactly.',
});

export const SIGN_IN_FROM_ANOTHER_DEVICE_DESCRIPTOR = msg({
	message: 'Sign in from another device',
	comment:
		'Button and title on the sign-in page: this device shows a QR code and a code, and a device where the user is already signed in approves the sign-in.',
});
