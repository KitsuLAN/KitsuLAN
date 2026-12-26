// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import test from 'node:test';
import {metrics} from './metrics.mjs';

const safe = {clear: 9, sensitive: 1, unknown: 2};
test('decode failures affect coverage only',()=>{
  const sensitive = {clear: 2, sensitive: 3, unknown: 3};
  assert.deepEqual(metrics({safe,sensitive}),{
    falsePositiveRate: 0.1, falseNegativeRate: 0.4, coverage: 0.75, accuracy: 0.8,
  });
});
test('one class cannot establish accuracy',()=>{
  const sensitive = {clear: 0, sensitive: 0, unknown: 0};
  assert.equal(metrics({safe,sensitive}).accuracy,null);
  assert.equal(metrics({safe,sensitive}).falseNegativeRate,null);
});
