// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {decide, sampleCount} from './sampling.mjs';

test('sampling is bounded, even and grows with duration', () => {
  assert.deepEqual([0.1, 1, 1.1, 3, 60].map(sampleCount), [4, 8, 10, 24, 24]);
});

test('one frame suffices for stills only', async () => {
  assert.equal(await decide(1, () => 0.85, 0.85), true);
  assert.equal(await decide(24, i => Number(i === 0), 0.85), false);
  assert.equal(await decide(24, i => Number(i === 1 || i === 3), 0.85), false);
});

test('every adjacent pair has a primary and a confirmation frame', async () => {
  for (let start=0; start<23; start++) {
    assert.equal(await decide(24, i => Number(i === start || i === start+1), 0.85), true);
  }
});

test('early decisions and interrupted confirmation', async () => {
  const seen = [];
  assert.equal(await decide(24, i => { seen.push(i); return 0; }, 0.85), false);
  assert.equal(seen.length,12);
  seen.length=0;
  assert.equal(await decide(24, i => { seen.push(i); return 1; }, 0.85), true);
  assert.deepEqual(seen,[0,2]);
  await assert.rejects(decide(4, i => {
    if (i===1) throw Error('expired');
    return Number(i===0);
  },0.85), /expired/);
});
