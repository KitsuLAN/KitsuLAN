// SPDX-License-Identifier: AGPL-3.0-or-later
// Новый вход (событие `NewLogin`, Р317) — любым способом; остальным устройствам человека.

import {UNKNOWN_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import type {NewLogin} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {i18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

const NEW_LOGIN_DESCRIPTOR = msg({
	message: 'New sign-in: {device} ({address}). If it was not you, sign out that device in Devices.',
	comment:
		'Notification on the other devices of the account after a new device signed in (with a password, a passkey, a recovery code or approval from another device). device is the name of the new device, such as "Chrome, macOS". address is its IP address. Devices is the name of the settings section.',
});

/** Кто и откуда вошёл: если это был не человек — новое устройство отзывают в «Устройствах». */
export function showNewLogin(login: NewLogin): void {
	const device = login.deviceName || i18n._(UNKNOWN_DESCRIPTOR);
	ToastCommands.createToast({
		type: 'info',
		timeout: 15_000,
		children: i18n._(NEW_LOGIN_DESCRIPTOR, {device, address: login.remoteIp}),
	});
}
