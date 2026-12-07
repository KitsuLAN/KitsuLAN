// SPDX-License-Identifier: AGPL-3.0-or-later
// Имя пользователя (Р370, уточнение Р30): то же правило, что в ядре (`Kitsulan.Identity.Username`) и в CHECK
// `username_form` базы, — вместо правила Fluxer. Общие случаи — services/core/test/fixtures/username_cases.json.
// Ядро хранит имя в нижнем регистре, поэтому заглавные латинские буквы здесь допустимы.

import type {MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';

export const USERNAME_MIN_LENGTH = 2;
export const USERNAME_MAX_LENGTH = 32;

const CHARACTERS = /^[a-z0-9._]*$/i;
const SEPARATORS = /^[a-z0-9]+(?:[._][a-z0-9]+)*$/i;

export const USERNAME_LENGTH_DESCRIPTOR = msg({
	message: 'Between {min} and {max} characters',
	comment: 'Username rule and form error (KitsuLAN). min and max are numbers of characters.',
});

export const USERNAME_CHARACTERS_DESCRIPTOR = msg({
	message: 'Only letters (a-z), numbers (0-9), dots (.) and underscores (_)',
	comment: 'Username rule and form error (KitsuLAN). Only Latin letters are allowed.',
});

export const USERNAME_SEPARATORS_DESCRIPTOR = msg({
	message: 'Dots and underscores only between letters or numbers',
	comment:
		'Username rule and form error (KitsuLAN): a dot or underscore cannot start or end the username, and two of them cannot stand together.',
});

export const USERNAME_RULE_DESCRIPTOR = msg({
	message:
		'A username has 2 to 32 characters: letters (a-z), numbers (0-9), dots and underscores. A dot or underscore goes only between letters or numbers. Capital letters become lowercase.',
	comment: 'Description in the change username dialog (KitsuLAN).',
});

export interface UsernameRuleCheck {
	readonly key: 'length' | 'characters' | 'separators';
	readonly valid: boolean;
	readonly descriptor: MessageDescriptor;
	readonly values?: Record<string, number>;
}

/** Каждое условие правила по отдельности — в порядке, в каком их проверяет ядро. */
export function usernameRuleChecks(username: string): ReadonlyArray<UsernameRuleCheck> {
	const characters = CHARACTERS.test(username);
	return [
		{
			key: 'length',
			valid: username.length >= USERNAME_MIN_LENGTH && username.length <= USERNAME_MAX_LENGTH,
			descriptor: USERNAME_LENGTH_DESCRIPTOR,
			values: {min: USERNAME_MIN_LENGTH, max: USERNAME_MAX_LENGTH},
		},
		{key: 'characters', valid: characters, descriptor: USERNAME_CHARACTERS_DESCRIPTOR},
		{
			key: 'separators',
			valid: username.length === 0 || !characters || SEPARATORS.test(username),
			descriptor: USERNAME_SEPARATORS_DESCRIPTOR,
		},
	];
}

/** Первое нарушенное условие или `null`, если имя подходит (занятость проверяет только ядро). */
export function usernameProblem(username: string): UsernameRuleCheck | null {
	return usernameRuleChecks(username).find((check) => !check.valid) ?? null;
}
