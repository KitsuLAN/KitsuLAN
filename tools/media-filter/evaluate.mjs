// SPDX-License-Identifier: AGPL-3.0-or-later
import {createHash} from 'node:crypto';
import {readdirSync, readFileSync, statSync} from 'node:fs';
import {join} from 'node:path';
import {metrics} from './metrics.mjs';

console.log = console.info = console.error;
const {classify} = await import('./classifier.mjs');

const thresholds = (process.env.THRESHOLDS || '0.5,0.7,0.85,0.95').split(',').map(Number);
if (!thresholds.every(t => t > 0 && t <= 1)) throw Error('Invalid thresholds');
const record = () => ({clear: 0, sensitive: 0, unknown: 0});
const rows = thresholds.map(threshold => ({threshold, safe: record(), sensitive: record()}));
const seen = new Map();
let duplicates = 0;
function* samples(dir) {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) yield* samples(path);
    else if (entry.isFile() && !entry.name.startsWith('.')) yield path;
  }
}
for (const label of ['safe', 'sensitive']) {
  for (const path of samples('/samples/' + label)) {
    let decisions = null;
    if (statSync(path).size <= 16 * 1024 * 1024) {
      const bytes = readFileSync(path);
      const key = createHash('sha256').update(bytes).digest('hex');
      if (seen.has(key)) {
        if (seen.get(key) !== label) throw Error('Conflicting labels');
        duplicates++;
        continue;
      }
      seen.set(key, label);
      try {
        decisions = await classify(bytes, /\.(mp4|webm|mov|avi|mkv|m4v|mpeg|ts)$/i.test(path), thresholds);
      } catch { /* Decode failures count separately. */ }
    }
    for (const [index, row] of rows.entries()) {
      row[label][decisions === null ? 'unknown' : decisions[index] ? 'sensitive' : 'clear']++;
    }
  }
}
for (const row of rows) Object.assign(row, metrics(row));
if (rows[0].coverage === null) throw Error('Empty sample');
process.stdout.write(JSON.stringify({duplicates, rows})+'\n');
