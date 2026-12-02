// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tdlib (© Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// tdutils/td/utils/Ed25519.cpp, `Ed25519::compute_shared_secret` — переход от координаты y точки
// Эдвардса к координате u Монтгомери, u = (1 + y) / (1 - y) mod p, на больших числах (`BigNum`).
//
// tdlib не распаковывает точку и не проверяет, что она на кривой: берёт 255 младших бит открытого
// ключа как y. Поэтому здесь своя арифметика по модулю p = 2^255 - 19, а не `EdwardsPoint` из
// curve25519-dalek. Вычисления не в постоянном времени: на входе только открытые ключи.

use crate::error::{Error, Result};

/// Число по модулю p: четыре 64-битных слова, младшее первым, всегда < p.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Fe([u64; 4]);

const P: [u64; 4] = [
    0xFFFF_FFFF_FFFF_FFED,
    0xFFFF_FFFF_FFFF_FFFF,
    0xFFFF_FFFF_FFFF_FFFF,
    0x7FFF_FFFF_FFFF_FFFF,
];

const P_MINUS_2: [u64; 4] = [
    0xFFFF_FFFF_FFFF_FFEB,
    0xFFFF_FFFF_FFFF_FFFF,
    0xFFFF_FFFF_FFFF_FFFF,
    0x7FFF_FFFF_FFFF_FFFF,
];

fn geq(a: &[u64; 4], b: &[u64; 4]) -> bool {
    for i in (0..4).rev() {
        if a[i] != b[i] {
            return a[i] > b[i];
        }
    }
    true
}

/// a - b без учёта знака; второй результат — был ли заём.
fn sub_raw(a: &[u64; 4], b: &[u64; 4]) -> ([u64; 4], bool) {
    let mut out = [0u64; 4];
    let mut borrow = false;
    for i in 0..4 {
        let (d1, b1) = a[i].overflowing_sub(b[i]);
        let (d2, b2) = d1.overflowing_sub(borrow as u64);
        out[i] = d2;
        borrow = b1 || b2;
    }
    (out, borrow)
}

/// a + b; второй результат — перенос из старшего слова.
fn add_raw(a: &[u64; 4], b: &[u64; 4]) -> ([u64; 4], bool) {
    let mut out = [0u64; 4];
    let mut carry = false;
    for i in 0..4 {
        let (s1, c1) = a[i].overflowing_add(b[i]);
        let (s2, c2) = s1.overflowing_add(carry as u64);
        out[i] = s2;
        carry = c1 || c2;
    }
    (out, carry)
}

/// Приведение числа меньше 2^256 по модулю p (не больше двух вычитаний).
fn reduce(mut a: [u64; 4]) -> Fe {
    while geq(&a, &P) {
        a = sub_raw(&a, &P).0;
    }
    Fe(a)
}

impl Fe {
    const ZERO: Fe = Fe([0, 0, 0, 0]);
    const ONE: Fe = Fe([1, 0, 0, 0]);

    /// 32 байта little-endian; старший бит должен быть уже сброшен.
    fn from_bytes(bytes: &[u8; 32]) -> Fe {
        let mut limbs = [0u64; 4];
        for (i, limb) in limbs.iter_mut().enumerate() {
            let mut word = [0u8; 8];
            word.copy_from_slice(&bytes[i * 8..i * 8 + 8]);
            *limb = u64::from_le_bytes(word);
        }
        reduce(limbs)
    }

    fn to_bytes(self) -> [u8; 32] {
        let mut out = [0u8; 32];
        for (i, limb) in self.0.iter().enumerate() {
            out[i * 8..i * 8 + 8].copy_from_slice(&limb.to_le_bytes());
        }
        out
    }

    fn add(self, other: Fe) -> Fe {
        // Оба меньше p < 2^255, сумма меньше 2^256 — переноса нет.
        let (sum, _) = add_raw(&self.0, &other.0);
        reduce(sum)
    }

    fn sub(self, other: Fe) -> Fe {
        let (diff, borrow) = sub_raw(&self.0, &other.0);
        if borrow {
            Fe(add_raw(&diff, &P).0)
        } else {
            Fe(diff)
        }
    }

    fn mul(self, other: Fe) -> Fe {
        let mut wide = [0u64; 8];
        for i in 0..4 {
            let mut carry: u128 = 0;
            for j in 0..4 {
                let cur = wide[i + j] as u128 + (self.0[i] as u128) * (other.0[j] as u128) + carry;
                wide[i + j] = cur as u64;
                carry = cur >> 64;
            }
            wide[i + 4] = carry as u64;
        }
        // 2^256 ≡ 38 (mod p): сворачиваем старшую половину.
        let mut folded = [0u64; 4];
        let mut carry: u128 = 0;
        for i in 0..4 {
            let cur = wide[i] as u128 + (wide[i + 4] as u128) * 38 + carry;
            folded[i] = cur as u64;
            carry = cur >> 64;
        }
        // carry ≤ 38: ещё одно сворачивание.
        let mut extra = (carry as u64) * 38;
        loop {
            let mut acc = extra as u128;
            for limb in folded.iter_mut() {
                let cur = *limb as u128 + acc;
                *limb = cur as u64;
                acc = cur >> 64;
            }
            if acc == 0 {
                break;
            }
            extra = 38;
        }
        reduce(folded)
    }

    fn pow(self, exponent: &[u64; 4]) -> Fe {
        let mut result = Fe::ONE;
        for i in (0..4).rev() {
            for bit in (0..64).rev() {
                result = result.mul(result);
                if (exponent[i] >> bit) & 1 == 1 {
                    result = result.mul(self);
                }
            }
        }
        result
    }

    fn invert(self) -> Option<Fe> {
        if self == Fe::ZERO {
            return None;
        }
        Some(self.pow(&P_MINUS_2))
    }
}

/// Координата u Монтгомери для открытого ключа Ed25519 — ровно как в tdlib: старший бит
/// сбрасывается, y берётся без проверки, при y ≡ 1 обратного нет — ошибка.
pub(crate) fn edwards_to_montgomery_u(public_key: &[u8; 32]) -> Result<[u8; 32]> {
    let mut y_bytes = *public_key;
    y_bytes[31] &= 127;
    let y = Fe::from_bytes(&y_bytes);
    let numerator = y.add(Fe::ONE);
    let denominator = Fe::ONE.sub(y);
    let inverse = denominator
        .invert()
        .ok_or_else(|| Error::plain("Failed to compute inverse"))?;
    Ok(numerator.mul(inverse).to_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;
    use curve25519_dalek::edwards::CompressedEdwardsY;

    #[test]
    fn matches_dalek_for_valid_points() {
        let mut rng = crate::rng::DeterministicRng::new(b"field");
        for _ in 0..200 {
            let mut seed = [0u8; 32];
            crate::rng::Rng::fill_bytes(&mut rng, &mut seed);
            let key = ed25519_dalek::SigningKey::from_bytes(&seed);
            let public = key.verifying_key().to_bytes();
            let point = CompressedEdwardsY(public).decompress().unwrap();
            let expected = point.to_montgomery().to_bytes();
            assert_eq!(edwards_to_montgomery_u(&public).unwrap(), expected);
        }
    }

    #[test]
    fn arithmetic_edges() {
        // y = 1 (и y = p + 1 после приведения) — обратного нет.
        let mut one = [0u8; 32];
        one[0] = 1;
        assert!(edwards_to_montgomery_u(&one).is_err());
        let mut p_plus_one = Fe(P).to_bytes();
        p_plus_one[0] = p_plus_one[0].wrapping_add(1);
        assert!(edwards_to_montgomery_u(&p_plus_one).is_err());
        // y = 0 → u = 1.
        let u = edwards_to_montgomery_u(&[0u8; 32]).unwrap();
        assert_eq!(u, Fe::ONE.to_bytes());
        // Старший бит игнорируется.
        let mut high = [0u8; 32];
        high[31] = 0x80;
        assert_eq!(edwards_to_montgomery_u(&high).unwrap(), u);
        // (p - 1)^2 = 1.
        let minus_one = Fe::ZERO.sub(Fe::ONE);
        assert_eq!(minus_one.mul(minus_one), Fe::ONE);
        let x = Fe([0x1234, 0x5678, 0x9abc, 0x0def]);
        assert_eq!(x.mul(x.invert().unwrap()), Fe::ONE);
    }
}
