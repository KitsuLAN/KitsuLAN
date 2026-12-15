// SPDX-License-Identifier: AGPL-3.0-or-later
// Текст ошибки ядра для человека (`common.v1.Error`, docs/contracts/transport.md § 1). Ядро пишет
// `message` и описания полей по-русски — на языке инстанса — и конкретнее любого общего текста: при
// русском интерфейсе показываются они. При другом языке — свой текст по причине (`reason`) с её
// значениями (`params`); причины нет или она незнакома — текст ядра. Внутренняя ошибка — только id
// запроса: его называют администратору, а текст ядра у неё — для журнала, не для человека.

import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {ConnectError} from '@connectrpc/connect';
import {
	type Error as KitsulanError,
	ErrorReason,
	FieldReason,
	type FieldViolation,
} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {ErrorCode} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {i18n, type MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';

/** Язык инстанса — язык текстов ядра (пока у всех инстансов русский). */
const INSTANCE_LANGUAGE = 'ru';

const speaksInstanceLanguage = (): boolean => i18n.locale.toLowerCase().startsWith(INSTANCE_LANGUAGE);

const REQUEST_ID_DESCRIPTOR = msg({
	message: 'Server error. Tell the administrator the request ID: {id}',
	comment: 'Shown with an unexpected server error (KitsuLAN). id is the request ID the administrator finds in the server log.',
});

const REASONS: Partial<Record<ErrorReason, MessageDescriptor>> = {
	[ErrorReason.SESSION_REQUIRED]: msg({message: 'Sign in to continue.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.SESSION_INVALID]: msg({message: 'Your session has ended. Sign in again.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.WRONG_CREDENTIALS]: msg({message: 'Wrong username or password.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.WRONG_RECOVERY_CODE]: msg({
		message: 'Wrong username or recovery code.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.WRONG_CODE]: msg({message: 'Wrong code.', comment: 'Server error reason (KitsuLAN): the authenticator app or recovery code.'}),
	[ErrorReason.WRONG_PASSWORD]: msg({message: 'Wrong password.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.PASSKEY_REFUSED]: msg({message: "The passkey didn't work.", comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.LOGIN_TICKET_STALE]: msg({
		message: 'The time to enter the code is up. Sign in again.',
		comment: 'Server error reason (KitsuLAN): the second sign-in step expired.',
	}),
	[ErrorReason.CHALLENGE_EXPIRED]: msg({
		message: 'The time for the passkey is up. Try again.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.ACCOUNT_DEACTIVATED]: msg({
		message: 'The server administrator has disabled this account.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.ATTACHMENTS_DISABLED]: msg({message: 'This server has no file storage.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.PUBLIC_FILES_DISABLED]: msg({
		message: 'Public files are turned off on this server.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.PASSKEYS_UNAVAILABLE]: msg({
		message: 'Passkeys work when the server has a domain name, not just an IP address.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.NO_PASSKEYS]: msg({message: 'You have no passkeys.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.OWNS_GUILDS]: msg({
		message: 'Transfer or delete your communities first.',
		comment: 'Server error reason (KitsuLAN): the account owns communities and cannot be deleted yet.',
	}),
	[ErrorReason.LAST_ADMIN]: msg({
		message: 'You are the last server administrator. Appoint another one first.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.ADMIN_TOTP_REQUIRED]: msg({
		message: 'Server administrators need sign-in with an authenticator app code. Turn it on in security settings.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.NODE_COPY_GONE]: msg({
		message: 'The server no longer has a copy of this file. It is only available by torrent.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.RELEASE_MESSAGE_LOCKED]: msg({
		message: "A release version can't be edited or deleted. Withdraw the release instead.",
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.EXTERNAL_LINKS_DISABLED]: msg({
		message: 'Short links to other sites are turned off on this server.',
		comment: 'Server error reason (KitsuLAN): the administrator has not allowed short links to other sites.',
	}),
	[ErrorReason.MESSAGE_TOO_LONG]: msg({
		message: 'The message is longer than {max, plural, one {# character} other {# characters}}.',
		comment: 'Server error reason (KitsuLAN). max is the instance limit.',
	}),
	[ErrorReason.GUILD_LIMIT]: msg({
		message: 'You are already in {max, plural, one {# community} other {# communities}}, the limit of this server.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.CHANNEL_LIMIT]: msg({
		message: 'The community already has {max, plural, one {# channel} other {# channels}}, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.ROLE_LIMIT]: msg({
		message: 'The community already has {max, plural, one {# role} other {# roles}}, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.REACTION_LIMIT]: msg({
		message: 'The message already has {max, plural, one {# different reaction} other {# different reactions}}, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.PIN_LIMIT]: msg({
		message: 'The channel already has {max, plural, one {# pinned message} other {# pinned messages}}, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.EMOJI_LIMIT]: msg({
		message: 'The community already has {max, plural, one {# emoji} other {# emoji}} of this kind, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.STICKER_LIMIT]: msg({
		message: 'The community already has {max, plural, one {# sticker} other {# stickers}}, the limit.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.SETTINGS_TOO_LARGE]: msg({message: 'The settings are too large.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.SHORT_LINK_LIMIT]: msg({
		message:
			'You already have {max, plural, one {# short link} other {# short links}}, the limit. Delete the ones you no longer need in Privacy settings.',
		comment: 'Server error reason (KitsuLAN). max is the limit of live short links per person.',
	}),
	[ErrorReason.TOO_FREQUENT]: msg({message: 'Too often. Try again in a moment.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.TOO_MANY_ATTEMPTS]: msg({message: 'Too many attempts. Try again later.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.LOGIN_PAUSED]: msg({
		message: 'Too many failed sign-ins. Try again later.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.SLOWMODE]: msg({message: 'Slow mode is on in this channel.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.REQUEST_IN_PROGRESS]: msg({message: 'The same request is still running.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.VERSION_CHANGED]: msg({
		message: 'Someone has already changed this. Reload and try again.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.USERNAME_TAKEN]: msg({message: 'This username is taken.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.PASSKEY_EXISTS]: msg({message: 'This passkey has already been added.', comment: 'Server error reason (KitsuLAN).'}),
	[ErrorReason.TOTP_ENABLED]: msg({
		message: 'Sign-in with an authenticator app code is already on.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.STORAGE_UNAVAILABLE]: msg({
		message: "The file storage isn't responding. Try again later.",
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.DISK_LOW]: msg({
		message: 'The server is running out of space: file uploads are paused. Messages still go through.',
		comment: 'Server error reason (KitsuLAN).',
	}),
	[ErrorReason.TIMED_OUT]: msg({
		message: 'You are timed out in this community and cannot communicate until it ends.',
		comment: 'Server error reason (KitsuLAN): a moderator timed the person out.',
	}),
	[ErrorReason.TEMPORARY_INVITE_REQUIRES_PRESENCE]: msg({
		message: 'This invite grants temporary membership: join while you are connected.',
		comment: 'Server error reason (KitsuLAN): a temporary membership invite needs a connected session.',
	}),
	[ErrorReason.ACCOUNT_TOO_NEW]: msg({
		message: 'This community lets accounts post 5 minutes after they are created.',
		comment: 'Server error reason (KitsuLAN): the community verification level requires an account at least 5 minutes old.',
	}),
	[ErrorReason.MEMBERSHIP_TOO_NEW]: msg({
		message: 'This community lets new members post 10 minutes after they join.',
		comment: 'Server error reason (KitsuLAN): the community verification level requires 10 minutes of membership.',
	}),
	[ErrorReason.FOLLOW_TARGET_NOT_ADULT]: msg({
		message: 'Announcements from an 18+ channel can only go to an 18+ channel.',
		comment: 'Server error reason (KitsuLAN): following an announcement channel marked 18+ needs a target channel marked 18+.',
	}),
	[ErrorReason.FOLLOW_TARGET_NEEDS_WARNING]: msg({
		message: 'Announcements from a channel with a content warning can only go to a channel with a content warning or marked 18+.',
		comment: 'Server error reason (KitsuLAN): following an announcement channel that shows a content warning needs a target that shows one too or is marked 18+.',
	}),
	[ErrorReason.SENSITIVE_MEDIA_BLOCKED]: msg`One or both of you have blocked sensitive media in this chat.`,
	[ErrorReason.MEMBER_DMS_DISABLED]: msg({
		message: 'The communities you share have turned off direct messages between members.',
		comment: 'Server error reason (KitsuLAN): every community the two people share turned off direct messages between members, so they cannot message or call each other.',
	}),
	[ErrorReason.VANITY_CODE_TAKEN]: msg({
		message: 'Vanity URL is taken by another community.',
		comment: 'Server error reason (KitsuLAN): the custom invite link a community tried to set is already taken by another community on this server.',
	}),
	[ErrorReason.SECOND_FACTOR_REQUIRED]: msg({
		message: 'This community requires two-factor authentication for moderation. Turn on an authenticator app or add a passkey.',
		comment: 'Server error reason (KitsuLAN): the community requires moderators to have two-factor authentication (an authenticator app or a passkey), and the person has neither; also shown to an owner who tries to turn the requirement on without it.',
	}),
	[ErrorReason.REPORT_FLOW_OUTDATED]: msg({
		message: 'The report form has changed. Open it again.',
		comment: 'Server error reason (KitsuLAN): the server updated the report questions while the person was answering, and the answers no longer fit them.',
	}),
	[ErrorReason.REPORT_EXISTS]: msg({
		message: 'You have already reported this.',
		comment: 'Server error reason (KitsuLAN): the person already sent a report about this message, profile or community.',
	}),
};

const FILE_TOO_LARGE_DESCRIPTOR = msg({
	message: 'The file is larger than {size}.',
	comment: 'Server error reason (KitsuLAN). size is the limit, such as 4 GB.',
});
const FILE_QUOTA_DESCRIPTOR = msg({
	message: 'The large file quota is used up: {used} of {quota}.',
	comment: 'Server error reason (KitsuLAN). used and quota are sizes, such as 1.5 GB.',
});
const FILE_QUOTA_FREES_DESCRIPTOR = msg({
	message: 'The large file quota is used up: {used} of {quota}. Space starts to free up on {date}.',
	comment: 'Server error reason (KitsuLAN). used and quota are sizes; date is when the oldest held file expires.',
});

const FIELD_TOO_SHORT_CHARS = msg({
	message: 'At least {min, plural, one {# character} other {# characters}}.',
	comment: 'Form field error (KitsuLAN).',
});
const FIELD_TOO_LONG_CHARS = msg({
	message: 'At most {max, plural, one {# character} other {# characters}}.',
	comment: 'Form field error (KitsuLAN).',
});
const FIELD_TOO_LONG_BYTES = msg({message: 'At most {size}.', comment: 'Form field error (KitsuLAN). size is a size, such as 16 KB.'});
const FIELD_RANGE = msg({message: 'From {min} to {max}.', comment: 'Form field error (KitsuLAN): a number range.'});
const FIELD_MIN = msg({message: 'At least {min}.', comment: 'Form field error (KitsuLAN): a number.'});
const FIELD_MAX = msg({message: 'At most {max}.', comment: 'Form field error (KitsuLAN): a number.'});
const FIELD_TOO_MANY = msg({message: 'No more than {max}.', comment: 'Form field error (KitsuLAN): items in a list.'});

const FIELDS: Partial<Record<FieldReason, MessageDescriptor>> = {
	[FieldReason.REQUIRED]: msg({message: 'Required.', comment: 'Form field error (KitsuLAN).'}),
	[FieldReason.BAD_FORMAT]: msg({message: 'Invalid format.', comment: 'Form field error (KitsuLAN).'}),
	[FieldReason.UNKNOWN_VALUE]: msg({message: 'Unknown value.', comment: 'Form field error (KitsuLAN).'}),
	[FieldReason.DUPLICATE]: msg({message: 'Repeated.', comment: 'Form field error (KitsuLAN): a value repeats in a list.'}),
	[FieldReason.TAKEN]: msg({message: 'Already taken.', comment: 'Form field error (KitsuLAN).'}),
	[FieldReason.NOT_FOUND]: msg({message: 'Not found.', comment: 'Form field error (KitsuLAN): refers to something that does not exist.'}),
	[FieldReason.WRONG]: msg({message: 'Wrong.', comment: 'Form field error (KitsuLAN): a wrong password, code or passkey.'}),
	[FieldReason.NOT_ALLOWED]: msg({message: 'Not allowed here.', comment: 'Form field error (KitsuLAN).'}),
};

const number = (value: string | undefined): number | null => {
	if (value === undefined || value === '') return null;
	const parsed = Number(value);
	return Number.isFinite(parsed) ? parsed : null;
};

const size = (bytes: string | undefined): string => formatFileSize(i18n.locale, number(bytes) ?? 0);

function reasonText(error: KitsulanError): string | null {
	const params = error.params;
	switch (error.reason) {
		case ErrorReason.FILE_TOO_LARGE:
			return i18n._(FILE_TOO_LARGE_DESCRIPTOR, {size: size(params.max)});
		case ErrorReason.FILE_QUOTA: {
			const values = {used: size(params.used), quota: size(params.quota)};
			const frees = number(params.frees_at_ms);
			if (frees === null) return i18n._(FILE_QUOTA_DESCRIPTOR, values);
			const date = new Date(frees).toLocaleDateString(i18n.locale, {day: 'numeric', month: 'long'});
			return i18n._(FILE_QUOTA_FREES_DESCRIPTOR, {...values, date});
		}
	}
	const descriptor = REASONS[error.reason];
	return descriptor === undefined ? null : i18n._(descriptor, {max: number(params.max) ?? 0});
}

function fieldReasonText(violation: FieldViolation): string | null {
	const {params} = violation;
	const min = number(params.min);
	const max = number(params.max);
	switch (violation.reason) {
		case FieldReason.TOO_SHORT:
			return min === null ? null : i18n._(FIELD_TOO_SHORT_CHARS, {min});
		case FieldReason.TOO_LONG:
			if (max === null) return null;
			return params.unit === 'bytes' ? i18n._(FIELD_TOO_LONG_BYTES, {size: size(params.max)}) : i18n._(FIELD_TOO_LONG_CHARS, {max});
		case FieldReason.OUT_OF_RANGE:
			if (min !== null && max !== null) return i18n._(FIELD_RANGE, {min, max});
			if (min !== null) return i18n._(FIELD_MIN, {min});
			return max === null ? null : i18n._(FIELD_MAX, {max});
		case FieldReason.TOO_MANY:
			return max === null ? null : i18n._(FIELD_TOO_MANY, {max});
	}
	const descriptor = FIELDS[violation.reason];
	return descriptor === undefined ? null : i18n._(descriptor);
}

/** Текст ошибки для человека; внутренняя — id запроса для администратора. */
export function errorText(error: KitsulanError): string {
	if (error.code === ErrorCode.INTERNAL && error.requestId !== '') {
		return i18n._(REQUEST_ID_DESCRIPTOR, {id: error.requestId});
	}
	return (!speaksInstanceLanguage() && reasonText(error)) || error.message;
}

/** Текст нарушения у поля формы. */
export function fieldText(violation: FieldViolation): string {
	return (!speaksInstanceLanguage() && fieldReasonText(violation)) || violation.description;
}

/** Текст ошибки вызова для человека: по `common.v1.Error`, если он пришёл, иначе — как есть. */
export function connectErrorText(error: unknown): string {
	const detail = kitsulanError(error);
	if (detail) return errorText(detail);
	return error instanceof ConnectError ? error.rawMessage : String(error);
}

/** Нарушения полей одной строкой; нет их — текст ошибки. */
export function connectErrorDetails(error: unknown): string {
	const detail = kitsulanError(error);
	const violations = detail?.fieldViolations.map(fieldText).join('; ');
	return violations || connectErrorText(error);
}
