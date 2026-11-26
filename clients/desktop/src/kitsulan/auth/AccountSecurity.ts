// SPDX-License-Identifier: AGPL-3.0-or-later

import {http} from '@app/features/platform/transport/RestTransport';
import Users from '@app/features/user/state/Users';
import type {User as WireUser} from '@fluxer/schema/src/domains/user/UserResponseSchemas';

interface AccountSecurityWire {
	readonly codes_left: number;
	readonly password_changed_at: string | null;
}

/**
 * Своё о безопасности учётной записи из `GetAccount` (`rest/AccountRoutes.ts`): сколько кодов
 * восстановления осталось и когда сменён пароль. Время пароля кладётся в свою карточку Fluxer
 * (`password_last_changed_at`): его строка «Пароль» в настройках читает оттуда.
 */
export async function loadAccountSecurity(): Promise<{codesLeft: number}> {
	const {body} = await http.get<AccountSecurityWire>('/users/@me/security');
	const userId = Users.currentUserId;
	if (userId !== null) {
		Users.handleUserUpdate({id: userId, password_last_changed_at: body.password_changed_at} as WireUser);
	}
	return {codesLeft: body.codes_left};
}
