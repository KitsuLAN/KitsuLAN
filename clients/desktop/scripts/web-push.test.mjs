// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {browserNotification} from '../src/kitsulan/push/BrowserNotification.ts';

test('private push has a fixed title and no remote resources', () => {
	const raw = JSON.stringify({kitsulan: 1, title: 'server', author: 'sender', icon: 'https://example.test/a'});
	assert.deepEqual(browserNotification(raw, 'ru-RU'), {title: 'KitsuLAN', body: 'Новое сообщение'});
	assert.deepEqual(browserNotification(raw, 'en'), {title: 'KitsuLAN', body: 'New message'});
});

test('mention previews hide internal IDs, including truncated mentions', () => {
	const raw = JSON.stringify({kitsulan: 1, body: '<@123>  <@&456> <#789> <@1234'});
	assert.equal(browserNotification(raw, 'en').body, '@user @role #channel @user');
	assert.equal(browserNotification(raw, 'ru').body, '@участник @роль #канал @участник');
});

test('preview is plain text and invalid events are ignored', () => {
	const raw = JSON.stringify({kitsulan: 1, author: 'fox', body: 'one\ntwo', url: 'https://example.test/'});
	assert.deepEqual(browserNotification(raw, 'en'), {title: 'KitsuLAN', body: 'fox · one two'});
	assert.equal(browserNotification('bad', 'en'), null);
	assert.equal(browserNotification('{"body":"oops"}', 'ru'), null);
});

test('explicit sender-only payload never renders text or media', () => {
	const raw = JSON.stringify({kitsulan: 1, sender_only: true, author: 'Fox', body: 'secret', image: 'https://example.test'});
	assert.deepEqual(browserNotification(raw, 'ru'), {title: 'KitsuLAN', body: 'Fox · Новое сообщение'});
	assert.deepEqual(browserNotification(JSON.stringify({kitsulan: 1, sender_only: true, author: 'Fox'}), 'en'),
		{title: 'KitsuLAN', body: 'Fox · New message'});
});
