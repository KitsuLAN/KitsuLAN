// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/MessageEncryption.{h,cpp}; encrypt/decrypt_message_for_one — из td/e2e/e2e_api.cpp.

use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::crypto::{aes256_cbc_decrypt, aes256_cbc_encrypt};
use crate::error::{Error, Result};
use crate::rng::Rng;

/// Наименьшая длина случайного префикса (`MIN_PADDING`).
pub const MIN_PADDING: usize = 16;

/// `MessageEncryption::hmac_sha256` / `hmac_sha512`.
pub use crate::crypto::{hmac_sha256, hmac_sha512};

/// `kdf_expand`: HMAC-SHA512(secret, info).
pub fn kdf_expand(random_secret: &[u8], info: &[u8]) -> Zeroizing<[u8; 64]> {
    Zeroizing::new(hmac_sha512(random_secret, info))
}

/// `calc_aes_cbc_state_from_hash`: ключ — первые 32 байта, вектор — следующие 16.
fn aes_state(hash: &[u8; 64]) -> (Zeroizing<[u8; 32]>, Zeroizing<[u8; 16]>) {
    let mut key = Zeroizing::new([0u8; 32]);
    key.copy_from_slice(&hash[..32]);
    let mut iv = Zeroizing::new([0u8; 16]);
    iv.copy_from_slice(&hash[32..48]);
    (key, iv)
}

/// Длина префикса: данные с префиксом кратны 16, префикс не короче `min_padding`.
fn prefix_size(data_size: usize, min_padding: usize) -> usize {
    ((min_padding + 15 + data_size) & !15) - data_size
}

/// `gen_random_prefix`: случайные байты, первый — длина префикса.
fn gen_random_prefix(data_size: usize, rng: &mut dyn Rng) -> Zeroizing<Vec<u8>> {
    let mut buf = Zeroizing::new(vec![0u8; prefix_size(data_size, MIN_PADDING)]);
    rng.fill_bytes(&mut buf);
    buf[0] = buf.len() as u8;
    buf
}

/// `gen_deterministic_prefix`: нули, первый байт — длина префикса.
fn gen_deterministic_prefix(data_size: usize) -> Zeroizing<Vec<u8>> {
    let mut buf = Zeroizing::new(vec![0u8; prefix_size(data_size, MIN_PADDING)]);
    buf[0] = buf.len() as u8;
    buf
}

fn extra_len(extra: &[u8]) -> Result<[u8; 4]> {
    let len = i32::try_from(extra.len()).map_err(|_| Error::plain("Additional data is too big"))?;
    Ok(len.to_le_bytes())
}

/// Результат шифрования: шифротекст и `large_msg_id` (HMAC-SHA256 открытого текста), который
/// звонок подписывает.
pub struct Encrypted {
    pub data: Vec<u8>,
    pub large_msg_id: [u8; 32],
}

/// `encrypt_data_with_prefix`: `data` уже с префиксом (кратна 16).
fn encrypt_data_with_prefix(data: &[u8], secret: &[u8], extra: &[u8]) -> Result<Encrypted> {
    debug_assert!(data.len().is_multiple_of(16));
    let large_secret = kdf_expand(secret, b"tde2e_encrypt_data");
    let encrypt_secret = &large_secret[..32];
    let hmac_secret = &large_secret[32..64];

    let mut tail = Zeroizing::new(Vec::with_capacity(data.len() + extra.len() + 4));
    tail.extend_from_slice(data);
    tail.extend_from_slice(extra);
    tail.extend_from_slice(&extra_len(extra)?);
    let large_msg_id = hmac_sha256(hmac_secret, &tail);
    let msg_id = &large_msg_id[..16];

    let mut out = Vec::with_capacity(data.len() + 16);
    out.extend_from_slice(msg_id);
    out.extend_from_slice(data);
    let (key, iv) = aes_state(&hmac_sha512(encrypt_secret, msg_id));
    aes256_cbc_encrypt(&key, &iv, &mut out[16..]);
    Ok(Encrypted {
        data: out,
        large_msg_id,
    })
}

fn with_prefix(prefix: &[u8], data: &[u8]) -> Zeroizing<Vec<u8>> {
    let mut combined = Zeroizing::new(Vec::with_capacity(prefix.len() + data.len()));
    combined.extend_from_slice(prefix);
    combined.extend_from_slice(data);
    combined
}

/// `encrypt_data`: случайный префикс 16–31 байт, затем шифрование с `additional_data`.
pub fn encrypt_data(
    data: &[u8],
    secret: &[u8],
    additional_data: &[u8],
    rng: &mut dyn Rng,
) -> Result<Encrypted> {
    let prefix = gen_random_prefix(data.len(), rng);
    encrypt_data_with_prefix(&with_prefix(&prefix, data), secret, additional_data)
}

/// Шифрование с детерминированным (нулевым) префиксом — как `EncryptionTest` в тестах tde2e;
/// нужно для проверочных векторов.
pub fn encrypt_data_deterministic(
    data: &[u8],
    secret: &[u8],
    additional_data: &[u8],
) -> Result<Encrypted> {
    let prefix = gen_deterministic_prefix(data.len());
    encrypt_data_with_prefix(&with_prefix(&prefix, data), secret, additional_data)
}

/// Результат расшифровки: открытый текст без префикса и `large_msg_id`.
pub struct Decrypted {
    pub data: Zeroizing<Vec<u8>>,
    pub large_msg_id: [u8; 32],
}

/// `decrypt_data`.
pub fn decrypt_data(encrypted_data: &[u8], secret: &[u8], extra: &[u8]) -> Result<Decrypted> {
    if encrypted_data.len() < 16 {
        return Err(Error::plain(
            "Failed to decrypt: encrypted_data is less than 16 bytes",
        ));
    }
    if !encrypted_data.len().is_multiple_of(16) {
        return Err(Error::plain(
            "Failed to decrypt: data size is not divisible by 16",
        ));
    }
    let large_secret = kdf_expand(secret, b"tde2e_encrypt_data");
    let encrypt_secret = &large_secret[..32];
    let hmac_secret = &large_secret[32..64];

    let (msg_id, body) = encrypted_data.split_at(16);
    let mut buf = Zeroizing::new(Vec::with_capacity(body.len() + extra.len() + 4));
    buf.extend_from_slice(body);
    let (key, iv) = aes_state(&hmac_sha512(encrypt_secret, msg_id));
    aes256_cbc_decrypt(&key, &iv, &mut buf[..]);
    buf.extend_from_slice(extra);
    buf.extend_from_slice(&extra_len(extra)?);

    let expected_large_msg_id = hmac_sha256(hmac_secret, &buf);
    if !bool::from(expected_large_msg_id[..16].ct_eq(msg_id)) {
        return Err(Error::plain("Failed to decrypt: msg_id mismatch"));
    }

    let decrypted = &buf[..body.len()];
    // Пустое тело с верным msg_id получить нельзя (префикс ≥ 16), но индекс проверяем.
    let prefix = *decrypted
        .first()
        .ok_or_else(|| Error::plain("Failed to decrypt: invalid prefix size"))?
        as usize;
    if prefix > decrypted.len() || prefix < MIN_PADDING {
        return Err(Error::plain("Failed to decrypt: invalid prefix size"));
    }
    Ok(Decrypted {
        data: Zeroizing::new(decrypted[prefix..].to_vec()),
        large_msg_id: expected_large_msg_id,
    })
}

/// `encrypt_header`: 32 байта заголовка шифруются ключом, производным от `secret` и msg_id
/// сообщения.
pub fn encrypt_header(
    decrypted_header: &[u8],
    encrypted_message: &[u8],
    secret: &[u8],
) -> Result<[u8; 32]> {
    if encrypted_message.len() < 16 {
        return Err(Error::plain(
            "Failed to encrypt header: encrypted_message is too small",
        ));
    }
    if decrypted_header.len() != 32 {
        return Err(Error::plain(
            "Failed to encrypt header: header must be 32 bytes",
        ));
    }
    let large_key = kdf_expand(secret, b"tde2e_encrypt_header");
    let encryption_key = &large_key[..32];
    let msg_id = &encrypted_message[..16];
    let (key, iv) = aes_state(&kdf_expand(encryption_key, msg_id));
    let mut out = [0u8; 32];
    out.copy_from_slice(decrypted_header);
    aes256_cbc_encrypt(&key, &iv, &mut out);
    Ok(out)
}

/// `decrypt_header`.
pub fn decrypt_header(
    encrypted_header: &[u8],
    encrypted_message: &[u8],
    secret: &[u8],
) -> Result<Zeroizing<[u8; 32]>> {
    if encrypted_message.len() < 16 {
        return Err(Error::plain("Failed to decrypt: invalid message size"));
    }
    if encrypted_header.len() != 32 {
        return Err(Error::plain("Failed to decrypt: invalid header size"));
    }
    let large_key = kdf_expand(secret, b"tde2e_encrypt_header");
    let encryption_key = &large_key[..32];
    let msg_id = &encrypted_message[..16];
    let (key, iv) = aes_state(&hmac_sha512(encryption_key, msg_id));
    let mut out = Zeroizing::new([0u8; 32]);
    out.copy_from_slice(encrypted_header);
    aes256_cbc_decrypt(&key, &iv, &mut out[..]);
    Ok(out)
}

/// `encrypt_message_for_one` из e2e_api: `encrypt_data` без дополнительных данных.
pub fn encrypt_message_for_one(
    secret: &[u8],
    message: &[u8],
    rng: &mut dyn Rng,
) -> Result<Vec<u8>> {
    Ok(encrypt_data(message, secret, &[], rng)?.data)
}

/// `decrypt_message_for_one` из e2e_api.
pub fn decrypt_message_for_one(secret: &[u8], encrypted: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    Ok(decrypt_data(encrypted, secret, &[])?.data)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rng::DeterministicRng;

    // MessageEncryption.simple из tde2e/test/e2e.cpp.
    #[test]
    fn simple() {
        let mut rng = DeterministicRng::new(b"message-encryption");
        let secret = b"secret";
        let data = b"some private data";
        let encrypted = encrypt_data(data, secret, &[], &mut rng).unwrap().data;
        assert_eq!(
            &decrypt_data(&encrypted, secret, &[]).unwrap().data[..],
            data
        );
        assert!(decrypt_data(&encrypted, b"wrong secret", &[]).is_err());
        assert!(decrypt_data(b"", secret, &[]).is_err());
        for len in [32usize, 33, 64, 128] {
            assert!(decrypt_data(&vec![b'a'; len], secret, &[]).is_err());
        }
        for len in 0..255usize {
            let data: Vec<u8> = (0..len).map(|i| b'a' + (i % 26) as u8).collect();
            let encrypted = encrypt_data(&data, secret, &[], &mut rng).unwrap().data;
            assert_eq!(encrypted.len() % 16, 0);
            assert_eq!(
                &decrypt_data(&encrypted, secret, &[]).unwrap().data[..],
                &data[..]
            );
        }
    }

    #[test]
    fn prefix_sizes() {
        for len in 0..64usize {
            let p = prefix_size(len, MIN_PADDING);
            assert!((16..32).contains(&p));
            assert_eq!((p + len) % 16, 0);
        }
    }
}
