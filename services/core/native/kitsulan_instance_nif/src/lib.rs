// SPDX-License-Identifier: AGPL-3.0-or-later
//! NIF ключа инстанса (Р366) — `Kitsulan.Instance.Native`.
//!
//! ML-DSA-44 (FIPS 204) крейта `libcrux-ml-dsa` — постквантовая половина составного ключа
//! инстанса MLDSA44-Ed25519 (RFC 10073). Составную подпись собирает ядро; здесь — только ML-DSA:
//! ключи из зерна и подпись с контекстом, которых нет в OTP 29. Случайные байты подписи даёт ядро.
//!
//! Подпись ML-DSA-44 — доли миллисекунды, сообщение составной подписи короткое (префикс, метка,
//! контекст, SHA-512 сообщения), поэтому всё — на обычном планировщике.

#![forbid(unsafe_code)]

use libcrux_ml_dsa::ml_dsa_44::{
    self, MLDSA44Signature, MLDSA44SigningKey, MLDSA44VerificationKey,
};
use libcrux_ml_dsa::{KEY_GENERATION_RANDOMNESS_SIZE, SIGNING_RANDOMNESS_SIZE};
use rustler::{Atom, Binary, Env, OwnedBinary};

mod atoms {
    rustler::atoms! { badarg, rejected }
}

fn binary<'a>(env: Env<'a>, data: &[u8]) -> Binary<'a> {
    let mut owned = OwnedBinary::new(data.len()).expect("binary allocation");
    owned.as_mut_slice().copy_from_slice(data);
    owned.release(env)
}

fn array<const N: usize>(data: &[u8]) -> Result<[u8; N], Atom> {
    data.try_into().map_err(|_| atoms::badarg())
}

/// Ключи из зерна ξ (32 байта, FIPS 204, алгоритм 6): `{открытый 1312 Б, закрытый 2560 Б}`.
#[rustler::nif]
fn mldsa44_keypair<'a>(env: Env<'a>, seed: Binary) -> Result<(Binary<'a>, Binary<'a>), Atom> {
    let seed = array::<KEY_GENERATION_RANDOMNESS_SIZE>(seed.as_slice())?;
    let pair = ml_dsa_44::generate_key_pair(seed);
    Ok((
        binary(env, pair.verification_key.as_slice()),
        binary(env, pair.signing_key.as_slice()),
    ))
}

/// Подпись с контекстом (до 255 байт), 2420 байт. `:rejected` — выборка отказа не уложилась в
/// предел попыток библиотеки (вероятность ничтожна): подписать снова с другими случайными байтами.
#[rustler::nif]
fn mldsa44_sign<'a>(
    env: Env<'a>,
    signing_key: Binary,
    message: Binary,
    context: Binary,
    randomness: Binary,
) -> Result<Binary<'a>, Atom> {
    let key = MLDSA44SigningKey::new(array(signing_key.as_slice())?);
    let randomness = array::<SIGNING_RANDOMNESS_SIZE>(randomness.as_slice())?;
    if context.len() > 255 {
        return Err(atoms::badarg());
    }
    match ml_dsa_44::sign(&key, message.as_slice(), context.as_slice(), randomness) {
        Ok(signature) => Ok(binary(env, signature.as_slice())),
        Err(_) => Err(atoms::rejected()),
    }
}

/// Проверка подписи с контекстом. Ключ или подпись не того размера — `false`.
#[rustler::nif]
fn mldsa44_verify(public_key: Binary, message: Binary, context: Binary, signature: Binary) -> bool {
    let (Ok(key), Ok(signature)) = (array(public_key.as_slice()), array(signature.as_slice()))
    else {
        return false;
    };
    ml_dsa_44::verify(
        &MLDSA44VerificationKey::new(key),
        message.as_slice(),
        context.as_slice(),
        &MLDSA44Signature::new(signature),
    )
    .is_ok()
}

rustler::init!("Elixir.Kitsulan.Instance.Native");
