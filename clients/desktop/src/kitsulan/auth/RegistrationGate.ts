// SPDX-License-Identifier: AGPL-3.0-or-later

import type {RuntimeConfigSnapshot} from '@app/features/app/state/InstanceSnapshotStore';

interface RegistrationCodes {
	/** Код из `?registration_url=` — приглашение на инстанс. */
	readonly registrationUrlCode: string | undefined;
	/** Код инвайта сообщества: его передаёт форме только страница `/invite/КОД`. */
	readonly inviteCode: string | undefined;
}

/**
 * Закрыта ли регистрация для формы. Fluxer открывает закрытую регистрацию только регистрационной
 * ссылкой. «По приглашению» у KitsuLAN — тоже `closed` (`instance/InstanceDiscovery.ts`, флаг
 * `admin_registration_urls_enabled`), но ядро принимает и инвайт любого сообщества инстанса: человек
 * регистрируется и сразу вступает (Р28). Режим «Никто» закрыт и с инвайтом.
 */
export function isRegistrationClosed(
	snapshot: Pick<RuntimeConfigSnapshot, 'registration'>,
	{registrationUrlCode, inviteCode}: RegistrationCodes,
): boolean {
	if (snapshot.registration.mode !== 'closed' || registrationUrlCode) return false;
	return !(inviteCode && snapshot.registration.admin_registration_urls_enabled);
}
