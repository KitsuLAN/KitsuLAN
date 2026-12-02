// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/Keys.{h,cpp} и tdutils/td/utils/Ed25519.{h,cpp} (подпись, проверка, общий секрет).

use core::fmt;

use curve25519_dalek::montgomery::MontgomeryPoint;
use ed25519_dalek::{Signer, SigningKey, Verifier, VerifyingKey};
use zeroize::Zeroizing;

use crate::crypto::{hmac_sha512, sha512};
use crate::error::{Error, Result};
use crate::field::edwards_to_montgomery_u;
use crate::rng::{Rng, random_array};

/// Подпись Ed25519 (64 байта).
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct Signature([u8; 64]);

impl Signature {
    pub const fn from_bytes(bytes: [u8; 64]) -> Signature {
        Signature(bytes)
    }

    /// `Signature::from_slice`: ровно 64 байта.
    pub fn from_slice(slice: &[u8]) -> Result<Signature> {
        let bytes: [u8; 64] = slice
            .try_into()
            .map_err(|_| Error::plain(format!("Invalid signature length: {}", slice.len())))?;
        Ok(Signature(bytes))
    }

    pub const fn to_bytes(&self) -> [u8; 64] {
        self.0
    }

    pub fn as_bytes(&self) -> &[u8; 64] {
        &self.0
    }
}

impl Default for Signature {
    fn default() -> Signature {
        Signature([0; 64])
    }
}

impl fmt::Debug for Signature {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Signature({}...)", hex8(&self.0))
    }
}

/// Открытый ключ Ed25519 — 32 байта как есть, без проверки точки (как в tde2e: ключ из блока
/// принимается любым, неверный просто не пройдёт проверку подписи).
#[derive(Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct PublicKey([u8; 32]);

impl PublicKey {
    pub const fn from_bytes(bytes: [u8; 32]) -> PublicKey {
        PublicKey(bytes)
    }

    /// `PublicKey::from_slice`: ровно 32 байта.
    pub fn from_slice(slice: &[u8]) -> Result<PublicKey> {
        let bytes: [u8; 32] = slice
            .try_into()
            .map_err(|_| Error::plain("Invalid length of public key"))?;
        Ok(PublicKey(bytes))
    }

    pub const fn to_bytes(&self) -> [u8; 32] {
        self.0
    }

    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }

    /// Проверка подписи (RFC 8032, без кофактора — как `EVP_DigestVerify` в OpenSSL).
    pub fn verify(&self, data: &[u8], signature: &Signature) -> Result<()> {
        let key = VerifyingKey::from_bytes(&self.0)
            .map_err(|_| Error::plain("Can't import public key"))?;
        let signature = ed25519_dalek::Signature::from_bytes(&signature.0);
        key.verify(data, &signature)
            .map_err(|_| Error::plain("Wrong signature"))
    }
}

impl fmt::Debug for PublicKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "EdPublicKey({}...)", hex8(&self.0))
    }
}

/// Закрытый ключ Ed25519 (32-байтовое зерно) вместе с открытым.
#[derive(Clone)]
pub struct PrivateKey {
    signing: SigningKey,
    public: PublicKey,
}

impl PrivateKey {
    /// `PrivateKey::generate`: 32 случайных байта зерна.
    pub fn generate(rng: &mut dyn Rng) -> PrivateKey {
        let seed = Zeroizing::new(random_array::<32>(rng));
        PrivateKey::from_bytes(&seed)
    }

    pub fn from_bytes(seed: &[u8; 32]) -> PrivateKey {
        let signing = SigningKey::from_bytes(seed);
        let public = PublicKey(signing.verifying_key().to_bytes());
        PrivateKey { signing, public }
    }

    /// `PrivateKey::from_slice`: ровно 32 байта.
    pub fn from_slice(slice: &[u8]) -> Result<PrivateKey> {
        let seed: Zeroizing<[u8; 32]> = Zeroizing::new(
            slice
                .try_into()
                .map_err(|_| Error::plain("Invalid private key length"))?,
        );
        Ok(PrivateKey::from_bytes(&seed))
    }

    pub fn to_bytes(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.signing.to_bytes())
    }

    pub fn public_key(&self) -> PublicKey {
        self.public
    }

    /// Подпись Ed25519 (детерминированная, RFC 8032).
    pub fn sign(&self, data: &[u8]) -> Signature {
        Signature(self.signing.sign(data).to_bytes())
    }

    /// `PrivateKey::compute_shared_secret`: X25519 от ключей Ed25519, переведённых в форму
    /// Монтгомери, затем HMAC-SHA512("tde2e_shared_secret", x25519)[0..32].
    pub fn compute_shared_secret(&self, public_key: &PublicKey) -> Result<Zeroizing<[u8; 32]>> {
        let x25519 = ed25519_shared_secret(public_key, &self.signing.to_bytes())?;
        let mac = Zeroizing::new(hmac_sha512(b"tde2e_shared_secret", &x25519[..]));
        let mut out = Zeroizing::new([0u8; 32]);
        out.copy_from_slice(&mac[..32]);
        Ok(out)
    }
}

impl fmt::Debug for PrivateKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "EdPrivateKey(pub={}...)", hex8(&self.public.0))
    }
}

/// `td::Ed25519::compute_shared_secret`: скаляр — SHA-512(зерно)[0..32] с обрезкой битов, точка —
/// u = (1 + y) / (1 - y); нулевой результат (точка малого порядка) — ошибка, как в OpenSSL.
fn ed25519_shared_secret(public_key: &PublicKey, seed: &[u8; 32]) -> Result<Zeroizing<[u8; 32]>> {
    let u = edwards_to_montgomery_u(&public_key.0)?;
    let hash = Zeroizing::new(sha512(seed));
    let mut scalar = Zeroizing::new([0u8; 32]);
    scalar.copy_from_slice(&hash[..32]);
    let shared = Zeroizing::new(MontgomeryPoint(u).mul_clamped(*scalar).to_bytes());
    if shared.iter().all(|byte| *byte == 0) {
        return Err(Error::plain("Failed to compute shared secret"));
    }
    Ok(shared)
}

fn hex8(bytes: &[u8]) -> String {
    bytes.iter().take(8).map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rng::DeterministicRng;

    // Keys.Sanity из tde2e/test/e2e.cpp.
    #[test]
    fn sanity() {
        let mut rng = DeterministicRng::new(b"keys");
        let pk = PrivateKey::generate(&mut rng);
        let hello_sign = pk.sign(b"hello");
        pk.public_key().verify(b"hello", &hello_sign).unwrap();
        let mut bad = hello_sign.to_bytes();
        bad[0] = bad[0].wrapping_add(1);
        assert!(
            pk.public_key()
                .verify(b"hello", &Signature::from_bytes(bad))
                .is_err()
        );
    }

    // Handshake.Pregenerated из tde2e/test/e2e.cpp: X25519 из ключей Ed25519
    // (`td::Ed25519::compute_shared_secret`, до HMAC).
    #[test]
    fn pregenerated_x25519() {
        use base64_url as b64;
        let alice_public = b64("RvG0CT5i8D-CYnfhp2akVC1tPRBIw-4X6ZqNBjH-mZI");
        let alice_private = b64("8NZGWKfRCJfiks74RG9_xHmYydarLiRsoq8VcJGPglg");
        let bob_public = b64("1V3BGwmbo-Mwsw7QlWKN4OZFPBP9z9VhFlZKRdzTrGw");
        let bob_private = b64("YMGoowtnZ99roUM2y5JRwiQrwGaNJ-ZRE5boy-l4aHg");
        let shared = b64("CU6NsPBw59neM9crFvxKELbtKgAkI7G8tDHsb4CmyVA");

        let alice = PrivateKey::from_slice(&alice_private).unwrap();
        let bob = PrivateKey::from_slice(&bob_private).unwrap();
        assert_eq!(alice.public_key().to_bytes().to_vec(), alice_public);
        assert_eq!(bob.public_key().to_bytes().to_vec(), bob_public);
        let ab = ed25519_shared_secret(&bob.public_key(), &alice.signing.to_bytes()).unwrap();
        let ba = ed25519_shared_secret(&alice.public_key(), &bob.signing.to_bytes()).unwrap();
        assert_eq!(ab.to_vec(), shared);
        assert_eq!(ba.to_vec(), shared);
        assert_eq!(
            alice.compute_shared_secret(&bob.public_key()).unwrap(),
            bob.compute_shared_secret(&alice.public_key()).unwrap()
        );
    }

    fn base64_url(text: &str) -> Vec<u8> {
        let mut bits: u32 = 0;
        let mut nbits = 0;
        let mut out = Vec::new();
        for c in text.bytes() {
            let v = match c {
                b'A'..=b'Z' => c - b'A',
                b'a'..=b'z' => c - b'a' + 26,
                b'0'..=b'9' => c - b'0' + 52,
                b'-' => 62,
                b'_' => 63,
                _ => continue,
            } as u32;
            bits = (bits << 6) | v;
            nbits += 6;
            if nbits >= 8 {
                nbits -= 8;
                out.push((bits >> nbits) as u8);
            }
        }
        out
    }

    #[test]
    fn small_order_point_is_rejected() {
        let mut rng = DeterministicRng::new(b"small");
        let pk = PrivateKey::generate(&mut rng);
        // y = -1: u = 0, X25519 даёт ноль.
        let mut minus_one = [0xffu8; 32];
        minus_one[0] = 0xec;
        minus_one[31] = 0x7f;
        assert!(
            pk.compute_shared_secret(&PublicKey::from_bytes(minus_one))
                .is_err()
        );
    }
}
