// SPDX-License-Identifier: AGPL-3.0-or-later
// Пользователи: карточка, ссылка по id, своя учётная запись.

import type {WebAuthnCredential} from '@app/features/user/state/WebAuthnCredentials';
import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {id, userBanner, userPartial} from '@app/kitsulan/rest/Convert';
import {customProfileBadgeKey} from '@fluxer/constants/src/BadgeConstants';
import {AccountTiers} from '@fluxer/constants/src/AccountTierConstants';
import {StatusTypes} from '@fluxer/constants/src/StatusConstants';
import {ProfileFieldPrivacyFlags, UserAuthenticatorTypes} from '@fluxer/constants/src/UserConstants';
import type {UserPartial, UserPrivate} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import {PresenceStatus} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import type {Credential, ProfileAbout, User} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';

export function ownProfile(about?: ProfileAbout) {
	return {
		bio: about?.bio || null,
		pronouns: about?.pronouns || null,
		accent_color: about?.accentColor ?? null,
		timezone: about?.timezone || null,
		hidden_profile_badges: [
			...(about?.hideAdminBadge ? ['instance_admin'] : []),
			...(about?.hiddenInstanceBadgeIds ?? []).map((badgeId) => customProfileBadgeKey(id(badgeId))),
		],
		timezone_privacy_flags: about?.timezonePrivacyFlags ?? ProfileFieldPrivacyFlags.EVERYONE,
	};
}

export const userCard = (user: User): UserPartial => userPartial(user);

/**
 * Пользователь, о котором известен только id. Fluxer сливает карточку с уже известной по
 * ключам (`User.withUpdates`, снимок загрузки), поэтому отсутствующие поля он не затирает.
 */
export const userRef = (userId: bigint): UserPartial => ({id: id(userId)}) as UserPartial;

/** Карточка без самого пользователя — когда ядро его не прислало (не должно, Р20). */
export const unknownUser = (userId: bigint): UserPartial => ({...userPartial(undefined), id: id(userId)});

/**
 * Своя учётная запись. Почты, премиума и возраста у KitsuLAN нет: поля Fluxer — нейтральные,
 * учётная запись подтверждена и с паролем (Р8), чтобы Fluxer не просил «закрепить» её. Когда сменён
 * пароль, карточка ядра не знает: оно приходит из `GetAccount` (`passwordChangedAtMs`), иначе — null.
 * Второй фактор (Р407): `totpEnabled` из `Synced` или `GetAccount`. «О себе» и
 * местоимения (Р293) — не в карточке, а рядом: `about` из `Synced`, `GetAccount` или `UpdateProfile`.
 */
export function selfUser(
	user: User,
	passwordChangedAtMs = 0n,
	totpEnabled = false,
	about?: ProfileAbout,
	passkeyMfa = false,
): UserPrivate {
	return {
		...userCard(user),
		...ownProfile(about),
		banner: userBanner(user),
		is_staff: false,
		email: null,
		// Второй фактор — TOTP или ключ (Р407); знают `Synced`, `GetAccount` и событие.
		mfa_enabled: totpEnabled || passkeyMfa,
		has_verified_phone: false,
		authenticator_types: authenticators(totpEnabled, passkeyMfa),
		verified: true,
		premium_type: null,
		premium_since: null,
		premium_until: null,
		premium_will_cancel: false,
		premium_billing_cycle: null,
		premium_lifetime_sequence: null,
		premium_grace_ends_at: null,
		premium_discriminator: false,
		premium_badge_hidden: false,
		premium_badge_masked: false,
		premium_badge_timestamp_hidden: false,
		premium_badge_sequence_hidden: false,
		premium_purchase_disabled: true,
		premium_enabled_override: false,
		premium_perks_disabled: false,
		password_last_changed_at: passwordChangedAtMs > 0n ? isoFromMs(passwordChangedAtMs) : null,
		last_voice_activity_sharing_change_at: null,
		required_actions: [],
		nsfw_allowed: true,
		pending_bulk_message_deletion: null,
		has_dismissed_premium_onboarding: true,
		has_ever_purchased: false,
		has_unread_gift_inventory: false,
		unread_gift_inventory_count: 0,
		traits: [],
		claimed: true,
		account_tier: AccountTiers.VERIFIED,
		verification_need: null,
		has_password: true,
		date_of_birth_required: false,
	};
}

/**
 * Своя карточка для обновления, а не для снимка: без времени смены пароля — Fluxer оставит то, что
 * узнал из `GetAccount`, а не затрёт его null. «О себе» и местоимения — так же: в карточке события их
 * нет (Р293), и пустые затёрли бы известные.
 */
export function selfUpdate(
	user: User,
): Omit<UserPrivate, 'password_last_changed_at' | 'mfa_enabled' | 'authenticator_types' | keyof ReturnType<typeof ownProfile>> {
	// Второго фактора карточка тоже не знает: его приносит `AccountSecurityUpdated` (Ш5.5а).
	const {
		password_last_changed_at: _password,
		mfa_enabled: _mfa,
		authenticator_types: _authenticators,
		bio: _bio,
		pronouns: _pronouns,
		accent_color: _color,
		timezone: _timezone,
		hidden_profile_badges: _hiddenBadges,
		timezone_privacy_flags: _privacy,
		...rest
	} = selfUser(user);
	return rest;
}

/** Своя запись с новым состоянием второго фактора — на `AccountSecurityUpdated` (Ш5.5а). */
/**
 * Свой ключ доступа (Ш5.5) — запись списка Fluxer. `rp_id` у ключей KitsuLAN — имя инстанса, на чьей
 * странице клиент: ключей старого домена Fluxer у нас нет (`passkey_migration`).
 */
export function webAuthnCredential(credential: Credential): WebAuthnCredential {
	return {
		id: id(credential.credentialId),
		name: credential.label,
		created_at: isoFromMs(credential.createdAtMs),
		last_used_at: credential.lastUsedAtMs > 0n ? isoFromMs(credential.lastUsedAtMs) : null,
		rp_id: typeof location === 'undefined' ? '' : location.hostname,
	};
}

export function selfSecurityUpdate(user: User, totpEnabled: boolean, passkeyMfa: boolean) {
	return {
		...selfUpdate(user),
		mfa_enabled: totpEnabled || passkeyMfa,
		authenticator_types: authenticators(totpEnabled, passkeyMfa),
	};
}

/** Статус ядра → статус Fluxer. «Невидимка» у ядра неотличима от «не в сети». */
export function fluxerStatus(status: PresenceStatus): string {
	switch (status) {
		case PresenceStatus.ONLINE:
			return StatusTypes.ONLINE;
		case PresenceStatus.IDLE:
			return StatusTypes.IDLE;
		case PresenceStatus.DO_NOT_DISTURB:
			return StatusTypes.DND;
		default:
			return StatusTypes.OFFLINE;
	}
}

/** Статус Fluxer → статус ядра; неизвестный — «в сети». */
export function presenceStatus(status: string | null | undefined): PresenceStatus {
	switch (status) {
		case StatusTypes.IDLE:
			return PresenceStatus.IDLE;
		case StatusTypes.DND:
			return PresenceStatus.DO_NOT_DISTURB;
		case StatusTypes.INVISIBLE:
		case StatusTypes.OFFLINE:
			return PresenceStatus.OFFLINE;
		default:
			return PresenceStatus.ONLINE;
	}
}

function authenticators(totp: boolean, passkey: boolean) {
	return [
		...(totp ? [UserAuthenticatorTypes.TOTP] : []),
		...(passkey ? [UserAuthenticatorTypes.WEBAUTHN] : []),
	];
}
