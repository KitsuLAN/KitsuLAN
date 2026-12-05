// SPDX-License-Identifier: AGPL-3.0-or-later

import WebAuthnCredentials from '@app/features/user/state/WebAuthnCredentials';

/**
 * Есть ли у себя второй фактор (Р315, Р364): код из приложения или ключ доступа. Fluxer знает только код
 * (`mfaEnabled`); свои ключи — в `WebAuthnCredentials` из `Synced` и `AccountSecurityUpdated`.
 */
export function hasSecondFactor(user: {readonly mfaEnabled?: boolean} | null | undefined): boolean {
	return Boolean(user?.mfaEnabled) || WebAuthnCredentials.credentials.length > 0;
}
