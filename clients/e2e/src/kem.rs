// SPDX-License-Identifier: AGPL-3.0-or-later
//! Постквантовая половина раздачи ключа звонка (Р366): ML-KEM-768 (FIPS 203, реализация libcrux).
//! Своё расширение KitsuLAN поверх tde2e, с C++ не совместимо — классические группы не меняются.
//!
//! - **Ключ.** Ключ ML-KEM участника выводится из его ключа Ed25519 на звонок: HMAC-SHA512 с меткой
//!   даёт 64 байта зерна генерации FIPS 203 (d ‖ z). Хранить и передавать его отдельно не нужно.
//! - **Связка.** Открытый ключ ML-KEM лежит в записи участника журнала под подписью его ключа
//!   Ed25519: состав пишет любой участник с правами, но чужой ключ ML-KEM за другого не подставит.
//! - **Секрет заголовка.** Комбинатор по образцу X-Wing (черновик CFRG): SHA3-256 от секрета ML-KEM,
//!   секрета X25519 (как в tde2e), эфемерного ключа, ключа получателя и метки. Ключ группы раскроет
//!   только тот, кто сломает обе половины.

use libcrux_ml_kem::mlkem768::{self, MlKem768Ciphertext, MlKem768KeyPair, MlKem768PublicKey};
use zeroize::Zeroizing;

use crate::crypto::hmac_sha512;
use crate::error::{Error, Result};
use crate::keys::{PrivateKey, PublicKey, Signature};
use crate::rng::{Rng, random_array};

/// Открытый ключ ML-KEM-768.
pub const PUBLIC_KEY_BYTES: usize = 1184;
/// Шифртекст ML-KEM-768.
pub const CIPHERTEXT_BYTES: usize = 1088;

const KEYGEN_LABEL: &[u8] = b"kitsulan_e2e_mlkem768_v1";
// Первые 4 байта («kits») не совпадают ни с одним номером конструктора, которым начинается то, что
// ещё подписывает ключ участника (блок, рассылка сверки, пакет звонка).
const BINDING_LABEL: &[u8] = b"kitsulan_e2e_kem_v1\0";
const HYBRID_LABEL: &[u8] = b"kitsulan_e2e_hybrid_v1";

fn key_pair(private_key: &PrivateKey) -> MlKem768KeyPair {
    let seed = Zeroizing::new(hmac_sha512(KEYGEN_LABEL, &private_key.to_bytes()[..]));
    mlkem768::generate_key_pair(*seed)
}

/// Открытый ключ ML-KEM участника с ключом Ed25519 `private_key`.
pub fn public_key(private_key: &PrivateKey) -> Vec<u8> {
    key_pair(private_key).pk().to_vec()
}

/// Что подписывает связка: метка, user_id, открытый ключ ML-KEM.
fn binding_payload(user_id: i64, kem_public_key: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(BINDING_LABEL.len() + 8 + kem_public_key.len());
    out.extend_from_slice(BINDING_LABEL);
    out.extend_from_slice(&user_id.to_le_bytes());
    out.extend_from_slice(kem_public_key);
    out
}

/// Подпись связки ключом участника.
pub fn sign_binding(private_key: &PrivateKey, user_id: i64, kem_public_key: &[u8]) -> Signature {
    private_key.sign(&binding_payload(user_id, kem_public_key))
}

/// Ключ ML-KEM участника годен: размер, проверка модуля (FIPS 203, 7.2) и подпись связки его ключом
/// Ed25519.
pub fn verify_binding(
    public_key: &PublicKey,
    user_id: i64,
    kem_public_key: &[u8],
    signature: &Signature,
) -> Result<()> {
    let key = parse_public_key(kem_public_key)?;
    if !mlkem768::validate_public_key(&key) {
        return Err(Error::plain("Invalid KEM public key"));
    }
    public_key.verify(&binding_payload(user_id, kem_public_key), signature)
}

fn parse_public_key(bytes: &[u8]) -> Result<MlKem768PublicKey> {
    MlKem768PublicKey::try_from(bytes).map_err(|_| Error::plain("Invalid KEM public key size"))
}

/// Инкапсуляция для открытого ключа `kem_public_key`: шифртекст и общий секрет.
pub fn encapsulate(
    kem_public_key: &[u8],
    rng: &mut dyn Rng,
) -> Result<(Vec<u8>, Zeroizing<[u8; 32]>)> {
    let key = parse_public_key(kem_public_key)?;
    let randomness = Zeroizing::new(random_array::<32>(rng));
    let (ciphertext, secret) = mlkem768::encapsulate(&key, *randomness);
    Ok((ciphertext.as_slice().to_vec(), Zeroizing::new(secret)))
}

/// Декапсуляция своим ключом (выведенным из `private_key`). Чужой или испорченный шифртекст
/// ошибки не даёт (неявный отказ FIPS 203) — секрет просто не тот, и заголовок не расшифруется.
pub fn decapsulate(private_key: &PrivateKey, ciphertext: &[u8]) -> Result<Zeroizing<[u8; 32]>> {
    let ciphertext = MlKem768Ciphertext::try_from(ciphertext)
        .map_err(|_| Error::plain("Invalid KEM ciphertext size"))?;
    let (secret_key, _) = key_pair(private_key).into_parts();
    let secret = Zeroizing::new(mlkem768::decapsulate(&secret_key, &ciphertext));
    // libcrux ключ не обнуляет — обнулить его байты здесь.
    drop(Zeroizing::new(<[u8; 2400]>::from(secret_key)));
    Ok(secret)
}

/// Секрет заголовка участника: SHA3-256(ss_ML-KEM ‖ ss_X25519 ‖ эфемерный ключ ‖ ключ получателя ‖
/// метка) — порядок X-Wing.
pub fn combine(
    kem_secret: &[u8; 32],
    x25519_secret: &[u8; 32],
    ephemeral: &PublicKey,
    recipient: &PublicKey,
) -> Zeroizing<[u8; 32]> {
    let mut input = Zeroizing::new(Vec::with_capacity(128 + HYBRID_LABEL.len()));
    input.extend_from_slice(kem_secret);
    input.extend_from_slice(x25519_secret);
    input.extend_from_slice(ephemeral.as_bytes());
    input.extend_from_slice(recipient.as_bytes());
    input.extend_from_slice(HYBRID_LABEL);
    Zeroizing::new(libcrux_sha3::sha256(&input))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rng::DeterministicRng;

    #[test]
    fn sizes_and_determinism() {
        let mut rng = DeterministicRng::new(b"kem");
        let key = PrivateKey::generate(&mut rng);
        let pk = public_key(&key);
        assert_eq!(pk.len(), PUBLIC_KEY_BYTES);
        assert_eq!(pk, public_key(&key), "ключ выводится из ключа Ed25519");
        let other = PrivateKey::generate(&mut rng);
        assert_ne!(pk, public_key(&other));
    }

    #[test]
    fn encapsulate_decapsulate() {
        let mut rng = DeterministicRng::new(b"kem-roundtrip");
        let key = PrivateKey::generate(&mut rng);
        let (ciphertext, secret) = encapsulate(&public_key(&key), &mut rng).unwrap();
        assert_eq!(ciphertext.len(), CIPHERTEXT_BYTES);
        assert_eq!(decapsulate(&key, &ciphertext).unwrap(), secret);

        // Чужой ключ и испорченный шифртекст — другой секрет, без ошибки.
        let other = PrivateKey::generate(&mut rng);
        assert_ne!(decapsulate(&other, &ciphertext).unwrap(), secret);
        let mut broken = ciphertext.clone();
        broken[0] ^= 1;
        assert_ne!(decapsulate(&key, &broken).unwrap(), secret);
        assert!(decapsulate(&key, &ciphertext[1..]).is_err());
        assert!(encapsulate(&public_key(&key)[1..], &mut rng).is_err());
    }

    #[test]
    fn binding() {
        let mut rng = DeterministicRng::new(b"kem-binding");
        let key = PrivateKey::generate(&mut rng);
        let pk = public_key(&key);
        let signature = sign_binding(&key, 7, &pk);
        verify_binding(&key.public_key(), 7, &pk, &signature).unwrap();
        // Другой user_id, чужой ключ Ed25519, другой ключ ML-KEM — отказ.
        assert!(verify_binding(&key.public_key(), 8, &pk, &signature).is_err());
        let other = PrivateKey::generate(&mut rng);
        assert!(verify_binding(&other.public_key(), 7, &pk, &signature).is_err());
        let other_pk = public_key(&other);
        assert!(verify_binding(&key.public_key(), 7, &other_pk, &signature).is_err());
        // Ключ ML-KEM с коэффициентом вне модуля: подпись верна, ключ — нет.
        let mut bad = pk.clone();
        bad[0] = 0xff;
        bad[1] = 0xff;
        let signature = sign_binding(&key, 7, &bad);
        assert!(verify_binding(&key.public_key(), 7, &bad, &signature).is_err());
    }

    #[test]
    fn combiner_binds_every_input() {
        let a = PublicKey::from_bytes([1; 32]);
        let b = PublicKey::from_bytes([2; 32]);
        let base = combine(&[3; 32], &[4; 32], &a, &b);
        assert_ne!(base, combine(&[5; 32], &[4; 32], &a, &b));
        assert_ne!(base, combine(&[3; 32], &[5; 32], &a, &b));
        assert_ne!(base, combine(&[3; 32], &[4; 32], &b, &b));
        assert_ne!(base, combine(&[3; 32], &[4; 32], &a, &a));
    }
}
