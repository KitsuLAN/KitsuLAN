// SPDX-License-Identifier: AGPL-3.0-or-later
// Наши сообщения Protobuf → формы данных Fluxer (snake_case JSON, id — строки).

import {normalizeLocale} from '@app/app/I18n';
import {Platform} from '@app/features/platform/types/Platform';
import {DELETED_USER_USERNAME, isMentionReplyPreference} from '@fluxer/constants/src/UserConstants';
import type {UserPartial} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import {ClientKind} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {type User, UserFlag} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {i18n} from '@lingui/core';

/** Snowflake: у нас bigint, у Fluxer — строка. */
export const id = (value: bigint): string => value.toString();

/** Строка Fluxer → bigint; пусто или не число — 0. */
export function snowflake(value: unknown): bigint {
	try {
		return typeof value === 'string' || typeof value === 'number' ? BigInt(value) : 0n;
	} catch {
		return 0n;
	}
}

export const hex = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');

/** Обратное к `hex`: BLAKE3 и прочие байты из строки Fluxer. */
export const bytesOfHex = (value: string): Uint8Array =>
	Uint8Array.from(value.match(/../g) ?? [], (pair) => Number.parseInt(pair, 16));

/** Флаг `UserFlag` в маске `User.flags`: номер бита, как у прав. */
export const hasUserFlag = (user: User, flag: UserFlag): boolean => ((BigInt(user.flags) >> BigInt(flag)) & 1n) === 1n;

/** Баннер профиля — hex BLAKE3 в Kitsunebi, как аватар; нет — `null`. */
export const userBanner = (user: User | undefined): string | null =>
	user && user.bannerBlake3.length > 0 ? hex(user.bannerBlake3) : null;

/**
 * Краткая карточка пользователя Fluxer. Discriminator у нас нет (Р11), имя пользователя — то же `username`.
 * Аватар — hex BLAKE3 картинки в Kitsunebi (`kitsulan:instance`, Р22); адрес собирает `ProfileImages`.
 */
export function userPartial(user: User | undefined): UserPartial {
	// Надгробие удалённой учётной записи (Р287) — как у сервера Fluxer: без имени и аватара.
	if (user !== undefined && hasUserFlag(user, UserFlag.DELETED)) {
		return {
			id: id(user.userId),
			username: DELETED_USER_USERNAME,
			discriminator: '0',
			global_name: 'Удалённый пользователь',
			avatar: null,
			avatar_color: null,
			flags: 0,
		};
	}
	return {
		id: user ? id(user.userId) : '0',
		username: user?.username ?? '',
		discriminator: '0',
		global_name: user?.displayName || null,
		...(user && {mention_flags: isMentionReplyPreference(user.mentionFlags) ? user.mentionFlags : 0}),
		avatar: user && user.avatarBlake3.length > 0 ? hex(user.avatarBlake3) : null,
		avatar_color: null,
		flags: 0,
		...(user && hasUserFlag(user, UserFlag.BOT) ? {bot: true} : {}),
	};
}

/**
 * Что клиент сообщает о себе при входе и в `Sync`: веб-клиент на телефоне — `MOBILE` (значок телефона у
 * других и имя устройства в списке, 29.11).
 */
export function clientInfo() {
	return {kind: Platform.isMobileBrowser ? ClientKind.MOBILE : ClientKind.WEB, version: '0.1.0'};
}

/** Язык интерфейса, загруженный на устройстве. */
export const deviceLocale = (): string => normalizeLocale(i18n.locale);

/** Имя устройства для списка устройств: браузер и система. */
export function deviceName(): string {
	const ua = typeof navigator === 'undefined' ? '' : navigator.userAgent;
	const browser = /Firefox\//.test(ua) ? 'Firefox' : /Edg\//.test(ua) ? 'Edge' : /Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'Браузер';
	const system = /Mac OS X/.test(ua) ? 'macOS' : /Windows/.test(ua) ? 'Windows' : /Android/.test(ua) ? 'Android' : /Linux/.test(ua) ? 'Linux' : /iPhone|iPad/.test(ua) ? 'iOS' : '';
	return system ? `${browser}, ${system}` : browser;
}
