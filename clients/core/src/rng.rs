// SPDX-License-Identifier: AGPL-3.0-or-later
//! Случайный разброс пауз переподключения и ключи мутаций: xorshift64* с зерном от драйвера.
//! Криптостойкость не нужна — нужно, чтобы клиенты не приходили к серверу все разом, ключи не
//! повторялись, а тесты были воспроизводимы.

pub(crate) struct Rng(u64);

impl Rng {
    pub(crate) fn new(seed: u64) -> Self {
        // Нулевое зерно у xorshift навсегда остаётся нулём.
        Self(if seed == 0 {
            0x9E37_79B9_7F4A_7C15
        } else {
            seed
        })
    }

    /// Случайные 64 бита — например, ключ идемпотентности мутации.
    pub(crate) fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    /// Равномерно в `0..=max`.
    pub(crate) fn up_to(&mut self, max: u64) -> u64 {
        if max == 0 { 0 } else { self.next() % (max + 1) }
    }
}
