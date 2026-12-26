// SPDX-License-Identifier: AGPL-3.0-or-later
export function sampleCount(duration) {
  return Math.min(24, Math.max(4, 2 * Math.ceil(duration * 4)));
}

// Alternating frames first. A second hit can be anywhere, but at least
// one must come from the primary pass. Never use a partial pass to clear.
export async function decide(count, score, threshold) {
  if (count === 1) return (await score(0)) >= threshold;
  let first = -1;
  for (let i = 0; i < count; i += 2) {
    if ((await score(i)) < threshold) continue;
    if (first >= 0) return true;
    first = i;
  }
  if (first < 0) return false;
  const neighbors = Array.from({length: count / 2}, (_, i) => 2 * i + 1);
  neighbors.sort((a, b) => Math.abs(a - first) - Math.abs(b - first));
  for (const i of neighbors) {
    if ((await score(i)) >= threshold) return true;
  }
  return false;
}
