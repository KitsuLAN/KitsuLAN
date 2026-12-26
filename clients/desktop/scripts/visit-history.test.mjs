// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {VisitHistory} from '../src/kitsulan/VisitHistory.ts';

const week = 7 * 86400000;
function page(channelId, ...times) {
	return {
		channelId,
		forEachBuffered(callback) {
			times.forEach((time) => callback({timestamp: new Date(time), id: String(time)}));
		},
	};
}

test('the seven-day boundary is inclusive and an idle page expires without events', (t) => {
	t.mock.timers.enable({apis: ['Date', 'setTimeout'], now: week + 5});
	const history = new VisitHistory();
	const removed = [];
	history.schedule(page('chat', 1, 5, 6), (ids) => {
		removed.push(ids);
		history.schedule(page('chat', 5, 6), (next) => removed.push(next));
	});
	t.mock.timers.tick(0);
	assert.deepEqual(removed, [['1']]);
	t.mock.timers.tick(1);
	assert.deepEqual(removed, [['1'], ['5']]);
});

test('a replaced page, revoked channel and account reset cancel obsolete callbacks', (t) => {
	t.mock.timers.enable({apis: ['Date', 'setTimeout'], now: week});
	const history = new VisitHistory();
	const fail = () => assert.fail('obsolete timer');
	history.schedule(page('a', 1), fail);
	history.schedule(page('b', 1), fail);
	history.schedule(page('a', 5), fail);
	history.cancel('b');
	t.mock.timers.tick(3);
	history.reset();
	t.mock.timers.tick(100);
});

test('late wakeup removes all expired rows in one pass', (t) => {
	t.mock.timers.enable({apis: ['Date', 'setTimeout'], now: week});
	const history = new VisitHistory();
	const removed = [];
	history.schedule(page('a', 1, 2, 3, 10), (ids) => removed.push(ids));
	t.mock.timers.tick(10);
	assert.deepEqual(removed, [['1', '2', '3']]);
});
