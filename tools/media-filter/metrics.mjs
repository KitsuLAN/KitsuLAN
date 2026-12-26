// SPDX-License-Identifier: AGPL-3.0-or-later
export function metrics({safe: a, sensitive: b}) {
  const negatives = a.clear + a.sensitive;
  const positives = b.clear + b.sensitive;
  const rate = (n, d) => d ? n/d : null;
  const verified = negatives + positives;
  return {
    falsePositiveRate: rate(a.sensitive, negatives),
    falseNegativeRate: rate(b.clear, positives),
    coverage: rate(verified, verified + a.unknown + b.unknown),
    accuracy: positives && negatives ? (a.clear+b.sensitive)/verified : null,
  };
}
