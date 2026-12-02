// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tdlib (© Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// tdutils/td/utils/crypto.{h,cpp} — SHA-256/512, HMAC, AES-256-CBC без дополнения (`AesCbcState`).

use aes::Aes256;
use aes::cipher::{BlockDecryptMut, BlockEncryptMut, KeyIvInit, generic_array::GenericArray};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256, Sha512};

pub fn sha256(data: &[u8]) -> [u8; 32] {
    Sha256::digest(data).into()
}

pub fn sha512(data: &[u8]) -> [u8; 64] {
    Sha512::digest(data).into()
}

pub fn hmac_sha256(key: &[u8], message: &[u8]) -> [u8; 32] {
    let mut mac =
        <Hmac<Sha256> as Mac>::new_from_slice(key).expect("HMAC принимает ключ любой длины");
    mac.update(message);
    mac.finalize().into_bytes().into()
}

pub fn hmac_sha512(key: &[u8], message: &[u8]) -> [u8; 64] {
    let mut mac =
        <Hmac<Sha512> as Mac>::new_from_slice(key).expect("HMAC принимает ключ любой длины");
    mac.update(message);
    mac.finalize().into_bytes().into()
}

/// Шифрование AES-256-CBC на месте; длина `data` кратна 16 (проверяет вызывающий).
pub(crate) fn aes256_cbc_encrypt(key: &[u8; 32], iv: &[u8; 16], data: &mut [u8]) {
    debug_assert!(data.len().is_multiple_of(16));
    let mut cipher = cbc::Encryptor::<Aes256>::new(key.into(), iv.into());
    for block in data.as_chunks_mut::<16>().0 {
        cipher.encrypt_block_mut(GenericArray::from_mut_slice(block));
    }
}

/// Расшифровка AES-256-CBC на месте; длина `data` кратна 16 (проверяет вызывающий).
pub(crate) fn aes256_cbc_decrypt(key: &[u8; 32], iv: &[u8; 16], data: &mut [u8]) {
    debug_assert!(data.len().is_multiple_of(16));
    let mut cipher = cbc::Decryptor::<Aes256>::new(key.into(), iv.into());
    for block in data.as_chunks_mut::<16>().0 {
        cipher.decrypt_block_mut(GenericArray::from_mut_slice(block));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // RFC 4231, тест 2.
    #[test]
    fn hmac_rfc4231() {
        let key = b"Jefe";
        let data = b"what do ya want for nothing?";
        assert_eq!(
            hex::encode(hmac_sha256(key, data)),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
        assert_eq!(
            hex::encode(hmac_sha512(key, data)),
            "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"
        );
    }

    // NIST SP 800-38A, F.2.5 (CBC-AES256), первые два блока.
    #[test]
    fn aes_cbc_nist() {
        let key: [u8; 32] =
            hex::decode("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
                .unwrap()
                .try_into()
                .unwrap();
        let iv: [u8; 16] = hex::decode("000102030405060708090a0b0c0d0e0f")
            .unwrap()
            .try_into()
            .unwrap();
        let mut data =
            hex::decode("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
                .unwrap();
        aes256_cbc_encrypt(&key, &iv, &mut data);
        assert_eq!(
            hex::encode(&data),
            "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d"
        );
        aes256_cbc_decrypt(&key, &iv, &mut data);
        assert_eq!(
            hex::encode(&data),
            "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"
        );
    }
}
