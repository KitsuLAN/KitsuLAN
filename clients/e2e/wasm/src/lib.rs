// SPDX-License-Identifier: AGPL-3.0-or-later
//! Шифрование звонков KitsuLAN в браузере (Ш7д, Р324–Р327) — обёртка `kitsulan-e2e` для
//! wasm-bindgen.
//!
//! - [`CallSession`] — главный поток: ключ участника на звонок, блок входа, журнал звонка (блоки и
//!   рассылки сверки от ядра), 4 эмодзи, блок уборки ушедших; наружу — эпохи для воркера.
//! - [`FrameCrypto`] — воркер шифрования LiveKit: пакеты tde2e с подписью отправителя по эпохам,
//!   которые ему передаёт главный поток.
//!
//! Случайность — `crypto.getRandomValues`, время — `performance.now()`: оба есть и в окне, и в
//! воркере; часы у каждого свои, и каждый объект живёт в одном из них.
//!
//! Ключ звонка раздаётся гибридно (Р366): участник входит с ключом ML-KEM-768, и в звонок, где
//! ключ группы раздан одной классикой, клиент не входит.

#![cfg(target_arch = "wasm32")]

use std::sync::Arc;

use js_sys::{Array, BigInt64Array, Uint8Array};
use kitsulan_e2e::{
    Call, CallEncryption, GroupParticipant, GroupState, PrivateKey, PublicKey, Rng, Timestamp,
    from_local_to_server,
};
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = crypto, js_name = getRandomValues)]
    fn get_random_values(buf: &mut [u8]);
    #[wasm_bindgen(js_namespace = performance, js_name = now)]
    fn performance_now() -> f64;
}

/// Права участника и не-участников — «добавлять и убирать» (правила ядра, `Kitsulan.Voice.E2E`).
const PERMISSIONS: i32 = 3;
/// Участник эпохи для воркера: user_id (8, LE), флаги (4), версия (4), открытый ключ (32).
const PARTICIPANT_BYTES: usize = 48;

struct JsRng;

impl Rng for JsRng {
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        // Не больше 65536 байт за раз; tde2e берёт по 32–64.
        for chunk in dest.chunks_mut(65_536) {
            get_random_values(chunk);
        }
    }
}

fn now() -> Timestamp {
    Timestamp::from_millis(performance_now().max(0.0) as u64)
}

fn js(err: kitsulan_e2e::Error) -> JsError {
    JsError::new(&err.to_string())
}

/// Звонок участника в главном потоке.
#[wasm_bindgen]
pub struct CallSession {
    user_id: i64,
    key: PrivateKey,
    call: Option<Call>,
}

#[wasm_bindgen]
impl CallSession {
    /// Новый участник `userId` с ключом на этот звонок.
    #[wasm_bindgen(constructor)]
    pub fn new(user_id: i64) -> CallSession {
        CallSession {
            user_id,
            key: PrivateKey::generate(&mut JsRng),
            call: None,
        }
    }

    /// Свой участник: версия 2 — ключ ML-KEM из ключа на звонок под его подписью; ключ эпохи
    /// привязан к хешу блока, как с версии 1.
    fn participant(&self) -> GroupParticipant {
        GroupParticipant::post_quantum(self.user_id, PERMISSIONS, &self.key)
    }

    fn call(&mut self) -> Result<&mut Call, JsError> {
        self.call
            .as_mut()
            .ok_or_else(|| JsError::new("call is not started"))
    }

    /// Блок входа (локальный формат): нулевой, если `lastBlock` не задан, иначе «вхожу сам»
    /// поверх последнего блока журнала (серверный формат).
    #[wasm_bindgen(js_name = joinBlock)]
    pub fn join_block(&self, last_block: Option<Vec<u8>>) -> Result<Vec<u8>, JsError> {
        let participant = self.participant();
        match last_block {
            None => {
                let group = GroupState {
                    participants: vec![participant],
                    external_permissions: PERMISSIONS,
                };
                Call::create_zero_block(&self.key, Arc::new(group), &mut JsRng)
            }
            Some(last) => Call::create_self_add_block(&self.key, &last, &participant, &mut JsRng),
        }
        .map_err(js)
    }

    /// Начать звонок со своего блока входа, который ядро приняло (локальный формат).
    pub fn start(&mut self, own_block: &[u8]) -> Result<(), JsError> {
        let server = from_local_to_server(own_block.to_vec()).map_err(js)?;
        let call =
            Call::create(self.user_id, self.key.clone(), &server, &mut JsRng, now()).map_err(js)?;
        require_post_quantum(&call)?;
        self.call = Some(call);
        Ok(())
    }

    /// Звонок начат и не сломан.
    #[wasm_bindgen(getter)]
    pub fn active(&self) -> bool {
        self.call
            .as_ref()
            .is_some_and(|call| call.get_status().is_ok())
    }

    /// Высота журнала у участника; -1 — звонок не начат или сломан.
    #[wasm_bindgen(getter)]
    pub fn height(&self) -> i32 {
        self.call
            .as_ref()
            .and_then(|call| call.get_height().ok())
            .unwrap_or(-1)
    }

    /// Блок журнала от ядра (серверный формат). Ошибка ломает звонок навсегда, как в tde2e; звонок,
    /// ставший классическим, — тоже.
    #[wasm_bindgen(js_name = applyBlock)]
    pub fn apply_block(&mut self, block: &[u8]) -> Result<(), JsError> {
        let call = self.call()?;
        call.apply_block(block, &mut JsRng, now()).map_err(js)?;
        if let Err(err) = require_post_quantum(call) {
            self.call = None;
            return Err(err);
        }
        Ok(())
    }

    /// Рассылка сверки от ядра (серверный формат). Ошибка звонок не ломает.
    #[wasm_bindgen(js_name = receiveBroadcast)]
    pub fn receive_broadcast(&mut self, message: &[u8]) -> Result<(), JsError> {
        self.call()?
            .receive_inbound_message(message)
            .map(|_| ())
            .map_err(js)
    }

    /// Свои рассылки сверки, которые надо отправить ядру (локальный формат).
    #[wasm_bindgen(js_name = pullOutbound)]
    pub fn pull_outbound(&mut self) -> Result<Array, JsError> {
        let messages = self.call()?.pull_outbound_messages().map_err(js)?;
        Ok(messages
            .iter()
            .map(|m| Uint8Array::from(m.as_slice()))
            .collect())
    }

    /// Четыре эмодзи сверки текущего блока; `undefined` — сверка ещё идёт.
    pub fn emoji(&self) -> Option<Array> {
        let state = self.call.as_ref()?.get_verification_state().ok()?;
        let emoji = state.emoji_fingerprints()?;
        Some(emoji.iter().map(|e| JsValue::from_str(e)).collect())
    }

    /// Кто в журнале (user_id).
    pub fn participants(&self) -> Result<BigInt64Array, JsError> {
        let call = self
            .call
            .as_ref()
            .ok_or_else(|| JsError::new("call is not started"))?;
        let ids: Vec<i64> = call
            .get_group_state()
            .map_err(js)?
            .participants
            .iter()
            .map(|p| p.user_id)
            .collect();
        Ok(BigInt64Array::from(ids.as_slice()))
    }

    /// Блок уборки (локальный формат): состав без `userIds`, новый общий ключ.
    #[wasm_bindgen(js_name = removeBlock)]
    pub fn remove_block(&mut self, user_ids: &[i64]) -> Result<Vec<u8>, JsError> {
        let call = self.call()?;
        let current = call.get_group_state().map_err(js)?;
        let group = GroupState {
            participants: current
                .participants
                .iter()
                .filter(|p| !user_ids.contains(&p.user_id))
                .cloned()
                .collect(),
            external_permissions: current.external_permissions,
        };
        call.build_change_state(Arc::new(group), &mut JsRng)
            .map_err(js)
    }

    /// Ключ участника — воркеру шифрования (`FrameCrypto`): он подписывает каждый пакет.
    #[wasm_bindgen(js_name = privateKey)]
    pub fn private_key(&self) -> Vec<u8> {
        self.key.to_bytes().to_vec()
    }

    #[wasm_bindgen(getter, js_name = userId)]
    pub fn user_id(&self) -> i64 {
        self.user_id
    }

    /// Текущая эпоха для воркера: `{epoch, hash, key, participants}`; `participants` — участники
    /// подряд по 48 байт (`FrameCrypto.addEpoch`).
    pub fn epoch(&self) -> Result<Epoch, JsError> {
        let call = self
            .call
            .as_ref()
            .ok_or_else(|| JsError::new("call is not started"))?;
        let group = call.get_group_state().map_err(js)?;
        let mut participants = Vec::with_capacity(group.participants.len() * PARTICIPANT_BYTES);
        for p in &group.participants {
            participants.extend_from_slice(&p.user_id.to_le_bytes());
            participants.extend_from_slice(&p.flags.to_le_bytes());
            participants.extend_from_slice(&p.version.to_le_bytes());
            participants.extend_from_slice(p.public_key.as_bytes());
        }
        Ok(Epoch {
            epoch: call.get_height().map_err(js)?,
            hash: call.last_block_hash().map_err(js)?.to_vec(),
            key: call.shared_key().map_err(js)?.to_vec(),
            participants,
        })
    }
}

/// Ключ группы раздан гибридно (Р366). Крейт не даёт постквантовой группе стать классической, а
/// свой участник всегда постквантовый, так что это последняя преграда, а не основная.
fn require_post_quantum(call: &Call) -> Result<(), JsError> {
    if call.get_group_state().map_err(js)?.is_post_quantum() {
        Ok(())
    } else {
        Err(JsError::new("call key is not post-quantum"))
    }
}

/// Эпоха звонка для воркера.
#[wasm_bindgen(getter_with_clone)]
pub struct Epoch {
    pub epoch: i32,
    pub hash: Vec<u8>,
    pub key: Vec<u8>,
    pub participants: Vec<u8>,
}

/// Шифрование кадров звонка в воркере: пакеты tde2e по эпохам, подпись каждого пакета.
#[wasm_bindgen]
pub struct FrameCrypto {
    encryption: CallEncryption,
}

#[wasm_bindgen]
impl FrameCrypto {
    /// Шифровальщик участника `userId` с его ключом (`CallSession.privateKey`).
    #[wasm_bindgen(constructor)]
    pub fn new(user_id: i64, private_key: &[u8]) -> Result<FrameCrypto, JsError> {
        let key = PrivateKey::from_slice(private_key).map_err(js)?;
        Ok(FrameCrypto {
            encryption: CallEncryption::new(user_id, key),
        })
    }

    /// Новая эпоха (`CallSession.epoch`): прежняя забывается через 10 с, как в tde2e.
    #[wasm_bindgen(js_name = addEpoch)]
    pub fn add_epoch(
        &mut self,
        epoch: i32,
        hash: &[u8],
        key: &[u8],
        participants: &[u8],
    ) -> Result<(), JsError> {
        let hash: [u8; 32] = hash
            .try_into()
            .map_err(|_| JsError::new("epoch hash must be 32 bytes"))?;
        let (chunks, rest) = participants.as_chunks::<PARTICIPANT_BYTES>();
        if !rest.is_empty() {
            return Err(JsError::new("bad participants"));
        }
        let mut list = Vec::with_capacity(chunks.len());
        for chunk in chunks {
            let int = |range: std::ops::Range<usize>| -> [u8; 4] {
                chunk[range].try_into().expect("4 bytes")
            };
            list.push(GroupParticipant {
                user_id: i64::from_le_bytes(chunk[0..8].try_into().expect("8 bytes")),
                flags: i32::from_le_bytes(int(8..12)),
                version: i32::from_le_bytes(int(12..16)),
                public_key: PublicKey::from_slice(&chunk[16..48]).map_err(js)?,
                // Воркеру ключи ML-KEM не нужны: он только подписывает и проверяет пакеты.
                kem: None,
            });
        }
        let group = Arc::new(GroupState {
            participants: list,
            external_permissions: PERMISSIONS,
        });
        let now = now();
        if epoch > 0 {
            self.encryption.forget_shared_key(epoch - 1, [0; 32], now);
        }
        self.encryption
            .add_shared_key(epoch, hash, key.to_vec().into(), group, now)
            .map_err(js)
    }

    /// Зашифровать кадр: первые `prefix` байт остаются открытыми (и подписаны).
    pub fn encrypt(
        &mut self,
        channel: i32,
        data: &[u8],
        prefix: usize,
    ) -> Result<Vec<u8>, JsError> {
        self.encryption
            .encrypt(channel, data, prefix, &mut JsRng, now())
            .map_err(js)
    }

    /// Расшифровать кадр участника `userId`.
    pub fn decrypt(&mut self, user_id: i64, channel: i32, data: &[u8]) -> Result<Vec<u8>, JsError> {
        self.encryption
            .decrypt(user_id, channel, data, now())
            .map_err(js)
    }
}
