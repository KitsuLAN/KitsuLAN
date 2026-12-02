// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): заменяет `td::Random::secure_bytes`, которым tde2e берёт случайность сам.

use sha2::{Digest, Sha256};

/// Источник криптографически стойкой случайности. Ядро не берёт её само: в WASM её передаёт
/// воркер (`crypto.getRandomValues`), в NIF — Erlang (`:crypto.strong_rand_bytes`), в тестах —
/// детерминированный генератор.
pub trait Rng {
    fn fill_bytes(&mut self, dest: &mut [u8]);
}

impl<R: Rng + ?Sized> Rng for &mut R {
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        (**self).fill_bytes(dest);
    }
}

/// Детерминированный генератор: SHA-256(зерно ‖ счётчик). Для тестов, фикстур и фаззинга —
/// не для настоящих ключей.
#[derive(Clone)]
pub struct DeterministicRng {
    seed: [u8; 32],
    counter: u64,
    block: [u8; 32],
    used: usize,
}

impl DeterministicRng {
    pub fn new(seed: &[u8]) -> DeterministicRng {
        DeterministicRng {
            seed: Sha256::digest(seed).into(),
            counter: 0,
            block: [0; 32],
            used: 32,
        }
    }
}

impl Rng for DeterministicRng {
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        for byte in dest {
            if self.used == self.block.len() {
                let mut hasher = Sha256::new();
                hasher.update(self.seed);
                hasher.update(self.counter.to_le_bytes());
                self.block = hasher.finalize().into();
                self.counter = self.counter.wrapping_add(1);
                self.used = 0;
            }
            *byte = self.block[self.used];
            self.used += 1;
        }
    }
}

/// Случайность ОС через `getrandom`. Сбой ОС — паника, как `CHECK` в `td::Random`.
#[cfg(feature = "getrandom")]
#[derive(Clone, Copy, Debug, Default)]
pub struct OsRng;

#[cfg(feature = "getrandom")]
impl Rng for OsRng {
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        if let Err(err) = getrandom::fill(dest) {
            panic!("getrandom: {err}");
        }
    }
}

pub(crate) fn random_array<const N: usize>(rng: &mut dyn Rng) -> [u8; N] {
    let mut out = [0u8; N];
    rng.fill_bytes(&mut out);
    out
}
