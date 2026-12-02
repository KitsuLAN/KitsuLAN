// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/Mnemonic.cpp, `Mnemonic::generate_verification_words` — 24 слова BIP-39 из хеша блока.

use crate::bip39::BIP39_ENGLISH;
use crate::crypto::hmac_sha512;

const VERIFICATION_WORD_COUNT: usize = 24;
const BITS_PER_WORD: usize = 11;

/// Слова проверки: HMAC-SHA512("MnemonicVerificationWords", data), по 11 бит на слово, биты в
/// байте — от младшего.
pub fn generate_verification_words(data: &[u8]) -> Vec<String> {
    let hash = hmac_sha512(b"MnemonicVerificationWords", data);
    let mut words = Vec::with_capacity(VERIFICATION_WORD_COUNT);
    let mut bit_pos = 0usize;
    for _ in 0..VERIFICATION_WORD_COUNT {
        let mut index = 0usize;
        for bit in 0..BITS_PER_WORD {
            if (hash[bit_pos / 8] >> (bit_pos % 8)) & 1 == 1 {
                index |= 1 << bit;
            }
            bit_pos += 1;
        }
        words.push(BIP39_ENGLISH[index % 2048].to_owned());
    }
    words
}
