// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/Blockchain.{h,cpp}; TL-объекты e2e.chain.* (td/generate/scheme/e2e_api.tl и код, который
// из неё генерирует tdlib); `sign`, `verify_signature`, `serialize_boxed` из td/e2e/utils.h.
//
// Цепочка блоков звонка: каждый блок подписан, ссылается на хеш предыдущего и несёт изменения
// (состав участников, общий ключ, значения). Хеш блока и подпись считаются от повторной
// сериализации разобранного блока, как в C++, поэтому разбор и запись повторяют tdlib байт в байт.
//
// KitsuLAN (Р366): участник с ключом ML-KEM (`groupParticipantPq`, версия 2) и общий ключ с
// шифртекстами ML-KEM (`sharedKeyPq`) — своё расширение, с tde2e не совместимо; группа либо вся
// постквантовая, либо вся классическая (та — байт в байт как в tdlib).

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::Arc;

use crate::bitstring::BitString;
use crate::crypto::sha256;
use crate::error::{Error, ErrorCode, Result};
use crate::kem;
use crate::keys::{PrivateKey, PublicKey, Signature};
use crate::tl::{TlReader, TlWriter};
use crate::trie::{self, TrieNode, TrieRef};

/// Номера конструкторов TL (генератор tdlib, e2e_api.tl).
pub mod tl_id {
    pub const BLOCK: i32 = 1_671_052_726; // 0x639a3db6
    pub const CHANGE_NOOP: i32 = -558_586_853;
    pub const CHANGE_SET_VALUE: i32 = -33_474_100;
    pub const CHANGE_SET_GROUP_STATE: i32 = 754_020_678;
    pub const CHANGE_SET_SHARED_KEY: i32 = -1_736_826_536;
    pub const GROUP_BROADCAST_NONCE_COMMIT: i32 = -783_209_753; // 0xd1512ae7
    pub const GROUP_BROADCAST_NONCE_REVEAL: i32 = -2_081_097_256; // 0x83f4f9d8
    pub const GROUP_PARTICIPANT: i32 = 418_617_119;
    pub const GROUP_STATE: i32 = 500_987_268;
    pub const SHARED_KEY: i32 = -1_971_028_353;
    // KitsuLAN (Р366), CRC32 строки схемы, как у генератора tdlib:
    // e2e.chain.groupParticipantPq user_id:long public_key:int256 flags:# add_users:flags.0?true
    //   remove_users:flags.1?true version:int kem_public_key:bytes kem_signature:int512
    //   = e2e.chain.GroupParticipant
    pub const GROUP_PARTICIPANT_PQ: i32 = -1_557_368_596; // 0xa32c70ec
    // e2e.chain.sharedKeyPq ek:int256 encrypted_shared_key:string dest_user_id:vector<long>
    //   dest_header:vector<bytes> dest_kem_ciphertext:vector<bytes> = e2e.chain.SharedKey
    pub const SHARED_KEY_PQ: i32 = 698_204_095; // 0x299dbfbf
    pub const STATE_PROOF: i32 = -692_684_314;
    pub const CALL_PACKET: i32 = 1_084_669_673;
    pub const CALL_PACKET_LARGE_MSG_ID: i32 = 484_797_485;
}

/// Флаги участника (`GroupParticipantFlags`).
pub mod flags {
    pub const ADD_USERS: i32 = 1 << 0;
    pub const REMOVE_USERS: i32 = 1 << 1;
    pub const SET_VALUE: i32 = 1 << 2;
    pub const ALL_PERMISSIONS: i32 = (1 << 3) - 1;
    pub const IS_PARTICIPANT: i32 = 1 << 30;
}

use flags::ALL_PERMISSIONS;

/// Версия участника с ключом ML-KEM (Р366): с неё ключ группы раздаётся гибридно.
pub const POST_QUANTUM_VERSION: i32 = 2;

/// Ключ ML-KEM-768 участника и подпись связки его ключом Ed25519 (`kem`).
#[derive(Clone, PartialEq, Eq)]
pub struct ParticipantKem {
    pub public_key: Vec<u8>,
    pub signature: Signature,
}

impl core::fmt::Debug for ParticipantKem {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        let head: String = self
            .public_key
            .iter()
            .take(8)
            .map(|b| format!("{b:02x}"))
            .collect();
        write!(
            f,
            "KemPublicKey({head}..., {} bytes)",
            self.public_key.len()
        )
    }
}

/// Участник группы: идентификатор, права, ключ, версия протокола; у постквантового — ещё ключ
/// ML-KEM.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GroupParticipant {
    pub user_id: i64,
    pub flags: i32,
    pub public_key: PublicKey,
    pub version: i32,
    pub kem: Option<ParticipantKem>,
}

impl GroupParticipant {
    /// Как агрегатная инициализация в C++: версия по умолчанию — 1.
    pub fn new(user_id: i64, flags: i32, public_key: PublicKey) -> GroupParticipant {
        GroupParticipant {
            user_id,
            flags,
            public_key,
            version: 1,
            kem: None,
        }
    }

    /// Постквантовый участник (Р366): версия 2, ключ ML-KEM из ключа `private_key` под его же
    /// подписью.
    pub fn post_quantum(user_id: i64, flags: i32, private_key: &PrivateKey) -> GroupParticipant {
        let kem_public_key = kem::public_key(private_key);
        let signature = kem::sign_binding(private_key, user_id, &kem_public_key);
        GroupParticipant {
            user_id,
            flags,
            public_key: private_key.public_key(),
            version: POST_QUANTUM_VERSION,
            kem: Some(ParticipantKem {
                public_key: kem_public_key,
                signature,
            }),
        }
    }

    pub fn add_users(&self) -> bool {
        self.flags & flags::ADD_USERS != 0
    }

    pub fn remove_users(&self) -> bool {
        self.flags & flags::REMOVE_USERS != 0
    }

    fn store_boxed(&self, w: &mut TlWriter) {
        w.store_i32(match self.kem {
            None => tl_id::GROUP_PARTICIPANT,
            Some(_) => tl_id::GROUP_PARTICIPANT_PQ,
        });
        w.store_i64(self.user_id);
        w.store_raw(self.public_key.as_bytes());
        // flags_ | add_users << 0 | remove_users << 1 — те же биты.
        w.store_i32(self.flags);
        w.store_i32(self.version);
        if let Some(kem) = &self.kem {
            w.store_string(&kem.public_key);
            w.store_raw(kem.signature.as_bytes());
        }
    }

    fn fetch_boxed(r: &mut TlReader<'_>) -> Result<GroupParticipant> {
        let constructor = r.fetch_i32()?;
        if constructor != tl_id::GROUP_PARTICIPANT && constructor != tl_id::GROUP_PARTICIPANT_PQ {
            return Err(Error::plain(format!(
                "Wrong constructor {constructor} found instead of {}",
                tl_id::GROUP_PARTICIPANT
            )));
        }
        let user_id = r.fetch_i64()?;
        let public_key = PublicKey::from_bytes(r.fetch_u256()?);
        let flags = r.fetch_flags()?;
        let version = r.fetch_i32()?;
        let kem = if constructor == tl_id::GROUP_PARTICIPANT_PQ {
            Some(ParticipantKem {
                public_key: r.fetch_string()?.to_vec(),
                signature: Signature::from_bytes(r.fetch_u512()?),
            })
        } else {
            None
        };
        Ok(GroupParticipant {
            user_id,
            flags,
            public_key,
            version,
            kem,
        })
    }
}

/// Права подписавшего блок.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Permissions {
    pub flags: i32,
}

impl Permissions {
    pub fn may_add_users(&self) -> bool {
        self.flags & flags::ADD_USERS != 0
    }
    pub fn may_remove_users(&self) -> bool {
        self.flags & flags::REMOVE_USERS != 0
    }
    pub fn may_set_value(&self) -> bool {
        self.flags & flags::SET_VALUE != 0
    }
    pub fn is_participant(&self) -> bool {
        self.flags & flags::IS_PARTICIPANT != 0
    }
    pub fn may_change_shared_key(&self) -> bool {
        self.is_participant() && (self.may_remove_users() || self.may_add_users())
    }
}

/// Состав группы.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GroupState {
    pub participants: Vec<GroupParticipant>,
    pub external_permissions: i32,
}

impl GroupState {
    pub fn is_empty(&self) -> bool {
        self.participants.is_empty()
    }

    /// Все участники — с ключом ML-KEM (Р366); у пустой группы — нет.
    pub fn is_post_quantum(&self) -> bool {
        !self.participants.is_empty() && self.participants.iter().all(|p| p.kem.is_some())
    }

    /// Наименьшая версия участников, в пределах 0..=255; у пустой группы — 0.
    pub fn version(&self) -> i32 {
        self.participants
            .iter()
            .map(|p| p.version)
            .min()
            .map_or(0, |v| v.clamp(0, 255))
    }

    pub fn get_participant(&self, user_id: i64) -> Result<&GroupParticipant> {
        self.participants
            .iter()
            .find(|p| p.user_id == user_id)
            .ok_or_else(|| Error::plain("Participant not found"))
    }

    pub fn get_participant_by_key(&self, public_key: &PublicKey) -> Result<&GroupParticipant> {
        self.participants
            .iter()
            .find(|p| p.public_key == *public_key)
            .ok_or_else(|| Error::plain("Participant not found"))
    }

    pub fn get_permissions(&self, public_key: &PublicKey, limit_permissions: i32) -> Permissions {
        let limit = limit_permissions & ALL_PERMISSIONS;
        match self.get_participant_by_key(public_key) {
            Ok(p) => Permissions {
                flags: (p.flags & limit) | flags::IS_PARTICIPANT,
            },
            Err(_) => Permissions {
                flags: self.external_permissions & limit,
            },
        }
    }

    /// Группа нулевого блока: пустая, внешним — все права (фиктивный блок -1).
    fn genesis() -> Arc<GroupState> {
        Arc::new(GroupState {
            participants: Vec::new(),
            external_permissions: ALL_PERMISSIONS,
        })
    }

    fn store(&self, w: &mut TlWriter) {
        w.store_vector_len(self.participants.len());
        for p in &self.participants {
            p.store_boxed(w);
        }
        w.store_i32(self.external_permissions);
    }

    fn fetch(r: &mut TlReader<'_>) -> Result<GroupState> {
        let count = r.fetch_vector_len()?;
        let mut participants = Vec::new();
        for _ in 0..count {
            participants.push(GroupParticipant::fetch_boxed(r)?);
        }
        let external_permissions = r.fetch_i32()?;
        Ok(GroupState {
            participants,
            external_permissions,
        })
    }
}

/// Общий ключ группы, зашифрованный для каждого участника. В постквантовой группе (Р366) у
/// каждого участника ещё шифртекст ML-KEM (`dest_kem_ciphertext`, в порядке `dest_user_id`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GroupSharedKey {
    pub ek: PublicKey,
    pub encrypted_shared_key: Vec<u8>,
    pub dest_user_id: Vec<i64>,
    pub dest_header: Vec<Vec<u8>>,
    pub dest_kem_ciphertext: Vec<Vec<u8>>,
}

impl GroupSharedKey {
    pub fn is_empty(&self) -> bool {
        *self == GroupSharedKey::default()
    }

    fn store_boxed(&self, w: &mut TlWriter) {
        let post_quantum = !self.dest_kem_ciphertext.is_empty();
        w.store_i32(if post_quantum {
            tl_id::SHARED_KEY_PQ
        } else {
            tl_id::SHARED_KEY
        });
        w.store_raw(self.ek.as_bytes());
        w.store_string(&self.encrypted_shared_key);
        w.store_vector_len(self.dest_user_id.len());
        for id in &self.dest_user_id {
            w.store_i64(*id);
        }
        w.store_vector_len(self.dest_header.len());
        for header in &self.dest_header {
            w.store_string(header);
        }
        if post_quantum {
            w.store_vector_len(self.dest_kem_ciphertext.len());
            for ciphertext in &self.dest_kem_ciphertext {
                w.store_string(ciphertext);
            }
        }
    }

    fn fetch_boxed(r: &mut TlReader<'_>) -> Result<GroupSharedKey> {
        let constructor = r.fetch_i32()?;
        if constructor != tl_id::SHARED_KEY && constructor != tl_id::SHARED_KEY_PQ {
            return Err(Error::plain(format!(
                "Wrong constructor {constructor} found instead of {}",
                tl_id::SHARED_KEY
            )));
        }
        let ek = PublicKey::from_bytes(r.fetch_u256()?);
        let encrypted_shared_key = r.fetch_string()?.to_vec();
        let count = r.fetch_vector_len()?;
        let mut dest_user_id = Vec::new();
        for _ in 0..count {
            dest_user_id.push(r.fetch_i64()?);
        }
        let count = r.fetch_vector_len()?;
        let mut dest_header = Vec::new();
        for _ in 0..count {
            dest_header.push(r.fetch_string()?.to_vec());
        }
        let mut dest_kem_ciphertext = Vec::new();
        if constructor == tl_id::SHARED_KEY_PQ {
            let count = r.fetch_vector_len()?;
            // Пустой вектор записался бы классическим конструктором: запись не та, что пришла.
            if count == 0 {
                return Err(Error::plain("Empty KEM ciphertext vector"));
            }
            for _ in 0..count {
                dest_kem_ciphertext.push(r.fetch_string()?.to_vec());
            }
        }
        Ok(GroupSharedKey {
            ek,
            encrypted_shared_key,
            dest_user_id,
            dest_header,
            dest_kem_ciphertext,
        })
    }
}

/// Изменение в блоке (`e2e.chain.Change`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Change {
    Noop { nonce: [u8; 32] },
    SetValue { key: Vec<u8>, value: Vec<u8> },
    SetGroupState(Arc<GroupState>),
    SetSharedKey(Arc<GroupSharedKey>),
}

impl Change {
    fn store_boxed(&self, w: &mut TlWriter) {
        match self {
            Change::Noop { nonce } => {
                w.store_i32(tl_id::CHANGE_NOOP);
                w.store_raw(nonce);
            }
            Change::SetValue { key, value } => {
                w.store_i32(tl_id::CHANGE_SET_VALUE);
                w.store_string(key);
                w.store_string(value);
            }
            Change::SetGroupState(state) => {
                w.store_i32(tl_id::CHANGE_SET_GROUP_STATE);
                w.store_i32(tl_id::GROUP_STATE);
                state.store(w);
            }
            Change::SetSharedKey(key) => {
                w.store_i32(tl_id::CHANGE_SET_SHARED_KEY);
                key.store_boxed(w);
            }
        }
    }

    fn fetch_boxed(r: &mut TlReader<'_>) -> Result<Change> {
        let constructor = r.fetch_i32()?;
        match constructor {
            tl_id::CHANGE_NOOP => Ok(Change::Noop {
                nonce: r.fetch_u256()?,
            }),
            tl_id::CHANGE_SET_VALUE => {
                let key = r.fetch_string()?.to_vec();
                let value = r.fetch_string()?.to_vec();
                Ok(Change::SetValue { key, value })
            }
            tl_id::CHANGE_SET_GROUP_STATE => {
                r.expect_constructor(tl_id::GROUP_STATE)?;
                Ok(Change::SetGroupState(Arc::new(GroupState::fetch(r)?)))
            }
            tl_id::CHANGE_SET_SHARED_KEY => Ok(Change::SetSharedKey(Arc::new(
                GroupSharedKey::fetch_boxed(r)?,
            ))),
            other => Err(unknown_constructor(other)),
        }
    }
}

fn unknown_constructor(constructor: i32) -> Error {
    Error::plain(format!(
        "Unknown constructor found 0x{:08x}",
        constructor as u32
    ))
}

/// Доказательство состояния после блока: хеш хранилища ключей и (если не изменились в блоке)
/// состав группы и общий ключ.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct StateProof {
    pub kv_hash: [u8; 32],
    pub group_state: Option<Arc<GroupState>>,
    pub shared_key: Option<Arc<GroupSharedKey>>,
}

impl StateProof {
    fn store(&self, w: &mut TlWriter) {
        let flags = (self.group_state.is_some() as i32) | ((self.shared_key.is_some() as i32) << 1);
        w.store_i32(flags);
        w.store_raw(&self.kv_hash);
        if let Some(state) = &self.group_state {
            w.store_i32(tl_id::GROUP_STATE);
            state.store(w);
        }
        if let Some(key) = &self.shared_key {
            key.store_boxed(w);
        }
    }

    fn fetch(r: &mut TlReader<'_>) -> Result<StateProof> {
        let flags = r.fetch_flags()?;
        let kv_hash = r.fetch_u256()?;
        let group_state = if flags & 1 != 0 {
            r.expect_constructor(tl_id::GROUP_STATE)?;
            Some(Arc::new(GroupState::fetch(r)?))
        } else {
            None
        };
        let shared_key = if flags & 2 != 0 {
            Some(Arc::new(GroupSharedKey::fetch_boxed(r)?))
        } else {
            None
        };
        Ok(StateProof {
            kv_hash,
            group_state,
            shared_key,
        })
    }
}

/// Блок цепочки (`e2e.chain.block`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Block {
    pub signature: Signature,
    pub prev_block_hash: [u8; 32],
    pub changes: Vec<Change>,
    pub height: i32,
    pub state_proof: StateProof,
    pub signature_public_key: Option<PublicKey>,
}

impl Default for Block {
    /// Фиктивный блок -1 пустой цепочки.
    fn default() -> Block {
        Block {
            signature: Signature::default(),
            prev_block_hash: [0; 32],
            changes: Vec::new(),
            height: -1,
            state_proof: StateProof::default(),
            signature_public_key: None,
        }
    }
}

impl Block {
    fn store_boxed(&self, w: &mut TlWriter, signature: &Signature) {
        w.store_i32(tl_id::BLOCK);
        w.store_raw(signature.as_bytes());
        w.store_i32(self.signature_public_key.is_some() as i32);
        w.store_raw(&self.prev_block_hash);
        w.store_vector_len(self.changes.len());
        for change in &self.changes {
            change.store_boxed(w);
        }
        w.store_i32(self.height);
        w.store_i32(tl_id::STATE_PROOF);
        self.state_proof.store(w);
        if let Some(key) = &self.signature_public_key {
            w.store_raw(key.as_bytes());
        }
    }

    /// `to_tl_serialized`: блок в локальном формате (с `e2e.chain.block#639a3db6`).
    pub fn to_tl_serialized(&self) -> Result<Vec<u8>> {
        let mut w = TlWriter::new();
        self.store_boxed(&mut w, &self.signature);
        w.finish()
    }

    /// Что подписывается: блок с нулевой подписью.
    fn signing_payload(&self) -> Result<Vec<u8>> {
        let mut w = TlWriter::new();
        self.store_boxed(&mut w, &Signature::default());
        w.finish()
    }

    /// `from_tl_serialized`: только локальный формат.
    pub fn from_tl_serialized(bytes: &[u8]) -> Result<Block> {
        let mut r = TlReader::new(bytes);
        let magic = r.fetch_i32()?;
        if magic != tl_id::BLOCK {
            return Err(Error::plain(format!(
                "Expected magic 0x{:08x}, but received 0x{:08x}",
                tl_id::BLOCK as u32,
                magic as u32
            )));
        }
        let signature = Signature::from_bytes(r.fetch_u512()?);
        let block_flags = r.fetch_flags()?;
        let prev_block_hash = r.fetch_u256()?;
        let count = r.fetch_vector_len()?;
        let mut changes = Vec::new();
        for _ in 0..count {
            changes.push(Change::fetch_boxed(&mut r)?);
        }
        let height = r.fetch_i32()?;
        r.expect_constructor(tl_id::STATE_PROOF)?;
        let state_proof = StateProof::fetch(&mut r)?;
        let signature_public_key = if block_flags & 1 != 0 {
            Some(PublicKey::from_bytes(r.fetch_u256()?))
        } else {
            None
        };
        r.fetch_end()?;
        Ok(Block {
            signature,
            prev_block_hash,
            changes,
            height,
            state_proof,
            signature_public_key,
        })
    }

    /// `calc_hash`: SHA-256 блока; у фиктивного блока -1 — нули.
    pub fn calc_hash(&self) -> Result<[u8; 32]> {
        if self.height == -1 {
            return Ok([0; 32]);
        }
        Ok(sha256(&self.to_tl_serialized()?))
    }

    pub fn sign_inplace(&mut self, private_key: &PrivateKey) -> Result<()> {
        self.signature = private_key.sign(&self.signing_payload()?);
        Ok(())
    }

    pub fn verify_signature(&self, public_key: &PublicKey) -> Result<()> {
        public_key
            .verify(&self.signing_payload()?, &self.signature)
            .map_err(|err| Error::with(ErrorCode::InvalidBlockInvalidSignature, err.message()))
    }
}

/// Рассылка проверки (`e2e.chain.GroupBroadcast`): обязательство на случайное число или его
/// раскрытие.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum GroupBroadcast {
    NonceCommit {
        signature: Signature,
        user_id: i64,
        chain_height: i32,
        chain_hash: [u8; 32],
        nonce_hash: [u8; 32],
    },
    NonceReveal {
        signature: Signature,
        user_id: i64,
        chain_height: i32,
        chain_hash: [u8; 32],
        nonce: [u8; 32],
    },
}

impl GroupBroadcast {
    pub fn user_id(&self) -> i64 {
        match self {
            GroupBroadcast::NonceCommit { user_id, .. }
            | GroupBroadcast::NonceReveal { user_id, .. } => *user_id,
        }
    }

    pub fn chain_height(&self) -> i32 {
        match self {
            GroupBroadcast::NonceCommit { chain_height, .. }
            | GroupBroadcast::NonceReveal { chain_height, .. } => *chain_height,
        }
    }

    pub fn chain_hash(&self) -> &[u8; 32] {
        match self {
            GroupBroadcast::NonceCommit { chain_hash, .. }
            | GroupBroadcast::NonceReveal { chain_hash, .. } => chain_hash,
        }
    }

    pub fn signature(&self) -> &Signature {
        match self {
            GroupBroadcast::NonceCommit { signature, .. }
            | GroupBroadcast::NonceReveal { signature, .. } => signature,
        }
    }

    fn store_boxed(&self, w: &mut TlWriter, signature: &Signature) {
        match self {
            GroupBroadcast::NonceCommit {
                user_id,
                chain_height,
                chain_hash,
                nonce_hash,
                ..
            } => {
                w.store_i32(tl_id::GROUP_BROADCAST_NONCE_COMMIT);
                w.store_raw(signature.as_bytes());
                w.store_i64(*user_id);
                w.store_i32(*chain_height);
                w.store_raw(chain_hash);
                w.store_raw(nonce_hash);
            }
            GroupBroadcast::NonceReveal {
                user_id,
                chain_height,
                chain_hash,
                nonce,
                ..
            } => {
                w.store_i32(tl_id::GROUP_BROADCAST_NONCE_REVEAL);
                w.store_raw(signature.as_bytes());
                w.store_i64(*user_id);
                w.store_i32(*chain_height);
                w.store_raw(chain_hash);
                w.store_raw(nonce);
            }
        }
    }

    /// Локальный формат (`serialize_boxed`).
    pub fn to_bytes(&self) -> Result<Vec<u8>> {
        let mut w = TlWriter::new();
        self.store_boxed(&mut w, self.signature());
        w.finish()
    }

    fn signing_payload(&self) -> Result<Vec<u8>> {
        let mut w = TlWriter::new();
        self.store_boxed(&mut w, &Signature::default());
        w.finish()
    }

    /// Разбор локального формата (`e2e_chain_GroupBroadcast::fetch` + `fetch_end`).
    pub fn from_bytes(bytes: &[u8]) -> Result<GroupBroadcast> {
        let mut r = TlReader::new(bytes);
        let constructor = r.fetch_i32()?;
        let broadcast = match constructor {
            tl_id::GROUP_BROADCAST_NONCE_COMMIT => GroupBroadcast::NonceCommit {
                signature: Signature::from_bytes(r.fetch_u512()?),
                user_id: r.fetch_i64()?,
                chain_height: r.fetch_i32()?,
                chain_hash: r.fetch_u256()?,
                nonce_hash: r.fetch_u256()?,
            },
            tl_id::GROUP_BROADCAST_NONCE_REVEAL => GroupBroadcast::NonceReveal {
                signature: Signature::from_bytes(r.fetch_u512()?),
                user_id: r.fetch_i64()?,
                chain_height: r.fetch_i32()?,
                chain_hash: r.fetch_u256()?,
                nonce: r.fetch_u256()?,
            },
            other => return Err(unknown_constructor(other)),
        };
        r.fetch_end()?;
        Ok(broadcast)
    }

    /// `sign(private_key, tl)`: подпись объекта с нулевой подписью.
    pub fn sign_inplace(&mut self, private_key: &PrivateKey) -> Result<()> {
        let signature = private_key.sign(&self.signing_payload()?);
        match self {
            GroupBroadcast::NonceCommit { signature: s, .. }
            | GroupBroadcast::NonceReveal { signature: s, .. } => *s = signature,
        }
        Ok(())
    }

    pub fn verify_signature(&self, public_key: &PublicKey) -> Result<()> {
        public_key
            .verify(&self.signing_payload()?, self.signature())
            .map_err(|err| Error::with(ErrorCode::InvalidBlockInvalidSignature, err.message()))
    }
}

/// Блоки и рассылки от сервера отличаются от локальных номером конструктора на единицу:
/// сервер прибавляет 1, клиент перед разбором вычитает.
fn is_good_magic(magic: i32) -> bool {
    magic == tl_id::BLOCK
        || magic == tl_id::GROUP_BROADCAST_NONCE_COMMIT
        || magic == tl_id::GROUP_BROADCAST_NONCE_REVEAL
}

fn read_magic(bytes: &[u8]) -> Option<i32> {
    let head: [u8; 4] = bytes.get(..4)?.try_into().ok()?;
    Some(i32::from_le_bytes(head))
}

fn write_magic(bytes: &mut [u8], magic: i32) {
    bytes[..4].copy_from_slice(&magic.to_le_bytes());
}

/// `Blockchain::is_from_server`.
pub fn is_from_server(bytes: &[u8]) -> bool {
    match read_magic(bytes) {
        Some(magic) => is_good_magic(magic.wrapping_sub(1)) && !is_good_magic(magic),
        None => false,
    }
}

/// `Blockchain::from_server_to_local`.
pub fn from_server_to_local(mut bytes: Vec<u8>) -> Result<Vec<u8>> {
    let magic = read_magic(&bytes).ok_or_else(|| Error::plain("Block is too short"))?;
    if is_good_magic(magic) {
        return Err(Error::plain("Trying to apply local block, not from server"));
    }
    write_magic(&mut bytes, magic.wrapping_sub(1));
    Ok(bytes)
}

/// `Blockchain::from_local_to_server`.
pub fn from_local_to_server(mut bytes: Vec<u8>) -> Result<Vec<u8>> {
    let magic = read_magic(&bytes).ok_or_else(|| Error::plain("Block is too short"))?;
    write_magic(&mut bytes, magic.wrapping_add(1));
    Ok(bytes)
}

/// `Blockchain::from_any_to_local`.
pub fn from_any_to_local(bytes: Vec<u8>) -> Result<Vec<u8>> {
    if is_from_server(&bytes) {
        from_server_to_local(bytes)
    } else {
        Ok(bytes)
    }
}

/// Какие проверки делать при применении блока.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ValidateOptions {
    pub validate_state_hash: bool,
    pub validate_signature: bool,
    pub permissions: i32,
}

impl Default for ValidateOptions {
    fn default() -> ValidateOptions {
        ValidateOptions {
            validate_state_hash: true,
            validate_signature: true,
            permissions: ALL_PERMISSIONS,
        }
    }
}

fn as_key(key: &[u8]) -> Result<[u8; 32]> {
    let key: [u8; 32] = key
        .try_into()
        .map_err(|_| Error::plain("Invalid key size"))?;
    if key.iter().all(|b| *b == 0) {
        return Err(Error::plain("Invalid zero key"));
    }
    Ok(key)
}

/// Хранилище ключ-значение блока (дерево; у звонка всегда пустое).
#[derive(Clone, Debug)]
pub struct KeyValueState {
    node: TrieRef,
}

impl Default for KeyValueState {
    fn default() -> KeyValueState {
        KeyValueState {
            node: TrieNode::empty(),
        }
    }
}

impl KeyValueState {
    /// `create_from_hash`: известен только хеш.
    fn from_hash(hash: [u8; 32]) -> KeyValueState {
        KeyValueState {
            node: TrieNode::pruned(hash),
        }
    }

    pub fn get_hash(&self) -> [u8; 32] {
        self.node.hash
    }

    pub fn get_value(&self, key: &[u8]) -> Result<Vec<u8>> {
        let key = as_key(key)?;
        trie::get(&self.node, &BitString::from_bytes(&key))
    }

    /// `set_value`: ключ — ровно 32 байта, не нулевой.
    pub fn set_value(&mut self, key: &[u8], value: &[u8]) -> Result<()> {
        let key = as_key(key)?;
        self.node = trie::set(&self.node, BitString::from_bytes(&key), value)?;
        Ok(())
    }
}

/// Состояние цепочки после последнего блока.
#[derive(Clone, Debug)]
pub struct State {
    key_value_state: KeyValueState,
    group_state: Arc<GroupState>,
    shared_key: Arc<GroupSharedKey>,
    has_set_value: bool,
    has_shared_key_change: bool,
    has_group_state_change: bool,
}

impl State {
    pub fn create_empty() -> State {
        State {
            key_value_state: KeyValueState::default(),
            group_state: Arc::new(GroupState::default()),
            shared_key: Arc::new(GroupSharedKey::default()),
            has_set_value: false,
            has_shared_key_change: false,
            has_group_state_change: false,
        }
    }

    pub fn group_state(&self) -> &Arc<GroupState> {
        &self.group_state
    }

    pub fn shared_key(&self) -> &Arc<GroupSharedKey> {
        &self.shared_key
    }

    pub fn key_value_state(&self) -> &KeyValueState {
        &self.key_value_state
    }

    fn reset_change_flags(&mut self) {
        self.has_set_value = false;
        self.has_shared_key_change = false;
        self.has_group_state_change = false;
    }

    fn set_value(&mut self, key: &[u8], value: &[u8], permissions: Permissions) -> Result<()> {
        if !permissions.may_set_value() {
            return Err(Error::with(
                ErrorCode::InvalidBlockNoPermissions,
                "Can't set value",
            ));
        }
        self.key_value_state.set_value(key, value)
    }

    pub fn validate_group_state(group_state: &GroupState) -> Result<()> {
        let mut user_ids = BTreeSet::new();
        let mut keys = BTreeSet::new();
        for p in &group_state.participants {
            user_ids.insert(p.user_id);
            keys.insert(p.public_key);
            if p.flags & !ALL_PERMISSIONS != 0 {
                return Err(Error::with(
                    ErrorCode::InvalidBlockInvalidGroupState,
                    "invalid permissions",
                ));
            }
        }
        if group_state.external_permissions & !ALL_PERMISSIONS != 0 {
            return Err(Error::with(
                ErrorCode::InvalidBlockInvalidGroupState,
                "invalid external permissions",
            ));
        }
        if user_ids.len() != group_state.participants.len() {
            return Err(Error::with(
                ErrorCode::InvalidBlockInvalidGroupState,
                "duplicate user_id",
            ));
        }
        if keys.len() != group_state.participants.len() {
            return Err(Error::with(
                ErrorCode::InvalidBlockInvalidGroupState,
                "duplicate public_key",
            ));
        }
        State::validate_post_quantum(group_state)
    }

    /// Р366: группа вся постквантовая или вся классическая — иначе раздача ключа откатилась бы к
    /// классике у части участников. Ключ ML-KEM — у версии 2 и выше и только у неё.
    fn validate_post_quantum(group_state: &GroupState) -> Result<()> {
        let invalid = |detail: &str| Error::with(ErrorCode::InvalidBlockInvalidGroupState, detail);
        let with_kem = group_state
            .participants
            .iter()
            .filter(|p| p.kem.is_some())
            .count();
        if with_kem != 0 && with_kem != group_state.participants.len() {
            return Err(invalid("mixed post-quantum and classical participants"));
        }
        for p in &group_state.participants {
            match &p.kem {
                Some(kem) => {
                    if p.version < POST_QUANTUM_VERSION {
                        return Err(invalid("KEM key in a classical participant version"));
                    }
                    if kem.public_key.len() != kem::PUBLIC_KEY_BYTES {
                        return Err(invalid("invalid KEM public key size"));
                    }
                }
                None if p.version >= POST_QUANTUM_VERSION => {
                    return Err(invalid("post-quantum participant version without KEM key"));
                }
                None => {}
            }
        }
        Ok(())
    }

    /// Р366: ключи ML-KEM участников, которых не было в `known` в том же виде, — годные и под
    /// подписью ключа Ed25519 самого участника. Прежних не перепроверяем: их проверили, когда они
    /// вошли, — так у блока уборки и входа одна-две проверки подписи, а не по одной на участника.
    fn verify_participant_keys(group_state: &GroupState, known: &GroupState) -> Result<()> {
        for p in &group_state.participants {
            let Some(participant_kem) = &p.kem else {
                continue;
            };
            if known.participants.contains(p) {
                continue;
            }
            kem::verify_binding(
                &p.public_key,
                p.user_id,
                &participant_kem.public_key,
                &participant_kem.signature,
            )
            .map_err(|err| {
                Error::with(
                    ErrorCode::InvalidBlockInvalidGroupState,
                    format!("KEM key of user {}: {}", p.user_id, err.message()),
                )
            })?;
        }
        Ok(())
    }

    fn set_group_state(
        &mut self,
        group_state: Arc<GroupState>,
        permissions: Permissions,
    ) -> Result<()> {
        State::validate_group_state(&group_state)?;
        let no_permissions =
            |detail: &str| Error::with(ErrorCode::InvalidBlockNoPermissions, detail);

        let old: BTreeMap<(i64, PublicKey), i32> = self
            .group_state
            .participants
            .iter()
            .map(|p| ((p.user_id, p.public_key), p.flags))
            .collect();
        let new: BTreeMap<(i64, PublicKey), i32> = group_state
            .participants
            .iter()
            .map(|p| ((p.user_id, p.public_key), p.flags))
            .collect();
        if (!self.group_state.external_permissions & group_state.external_permissions) != 0 {
            return Err(no_permissions("Can't increase external permissions"));
        }

        let mut needed_flags = 0;
        for key in old.keys() {
            if !new.contains_key(key) && !permissions.may_remove_users() {
                return Err(no_permissions("Can't remove users"));
            }
        }
        for (key, flags) in &new {
            match old.get(key) {
                None => {
                    if !permissions.may_add_users() {
                        return Err(no_permissions("Can't add users"));
                    }
                    needed_flags |= flags;
                }
                Some(old_flags) if flags != old_flags => {
                    if !permissions.may_add_users() || !permissions.may_remove_users() {
                        return Err(no_permissions("Can't add users"));
                    }
                    needed_flags |= flags & !old_flags;
                }
                Some(_) => {}
            }
        }
        let missing_flags = needed_flags & !(permissions.flags & ALL_PERMISSIONS);
        if missing_flags != 0 {
            return Err(no_permissions("Can't give more permissions than we have"));
        }
        // Р366: постквантовая группа классической не становится — откат раздачи ключа к одной
        // классике под видом смены состава.
        if self.group_state.is_post_quantum()
            && !group_state.is_post_quantum()
            && !group_state.is_empty()
        {
            return Err(Error::with(
                ErrorCode::InvalidBlockInvalidGroupState,
                "post-quantum group can't become classical",
            ));
        }
        State::verify_participant_keys(&group_state, &self.group_state)?;
        self.group_state = group_state;
        Ok(())
    }

    fn clear_shared_key(&mut self, permissions: Permissions) -> Result<()> {
        if !permissions.may_change_shared_key() {
            return Err(Error::with(
                ErrorCode::InvalidBlockNoPermissions,
                "Can't clear shared key",
            ));
        }
        self.shared_key = Arc::new(GroupSharedKey::default());
        Ok(())
    }

    pub fn validate_shared_key(
        shared_key: &GroupSharedKey,
        group_state: &GroupState,
    ) -> Result<()> {
        if shared_key.is_empty() {
            return Ok(());
        }
        let invalid =
            |detail: &str| Error::with(ErrorCode::InvalidBlockInvalidSharedSecret, detail);
        if shared_key.dest_user_id.len() != shared_key.dest_header.len() {
            return Err(invalid("different number of users and headers"));
        }
        if shared_key.dest_user_id.len() != group_state.participants.len() {
            return Err(invalid("wrong number of users"));
        }
        let participants: BTreeSet<i64> = shared_key.dest_user_id.iter().copied().collect();
        if participants.len() != shared_key.dest_user_id.len() {
            return Err(invalid("duplicate users"));
        }
        for p in &group_state.participants {
            if !participants.contains(&p.user_id) {
                return Err(invalid("unknown user_id"));
            }
        }
        // Р366: в постквантовой группе — шифртекст ML-KEM каждому, в классической — ни одного.
        if group_state.is_post_quantum() {
            if shared_key.dest_kem_ciphertext.len() != shared_key.dest_user_id.len() {
                return Err(invalid("different number of users and KEM ciphertexts"));
            }
            if shared_key
                .dest_kem_ciphertext
                .iter()
                .any(|c| c.len() != kem::CIPHERTEXT_BYTES)
            {
                return Err(invalid("invalid KEM ciphertext size"));
            }
        } else if !shared_key.dest_kem_ciphertext.is_empty() {
            return Err(invalid("KEM ciphertexts in a classical group"));
        }
        Ok(())
    }

    fn set_shared_key(
        &mut self,
        shared_key: Arc<GroupSharedKey>,
        permissions: Permissions,
    ) -> Result<()> {
        if !self.shared_key.is_empty() {
            return Err(Error::plain("Shared key is already set"));
        }
        if !permissions.may_change_shared_key() {
            return Err(Error::with(
                ErrorCode::InvalidBlockNoPermissions,
                "Can't set shared key",
            ));
        }
        State::validate_shared_key(&shared_key, &self.group_state)?;
        self.shared_key = shared_key;
        Ok(())
    }

    pub fn validate_state(&self, state_proof: &StateProof) -> Result<()> {
        if state_proof.kv_hash != self.key_value_state.get_hash() {
            return Err(Error::plain("State hash mismatch"));
        }
        let group =
            |detail: &str| Error::with(ErrorCode::InvalidBlockInvalidStateProofGroup, detail);
        let secret =
            |detail: &str| Error::with(ErrorCode::InvalidBlockInvalidStateProofSecret, detail);

        if !self.has_group_state_change && !self.has_set_value {
            return Err(Error::with(
                ErrorCode::InvalidBlockNoChanges,
                "There must be at least SetValue or SetGroupState changes",
            ));
        }
        match (&state_proof.group_state, self.has_group_state_change) {
            (Some(_), true) => {
                return Err(group(
                    "Group state must be omitted when there is a group state change",
                ));
            }
            (None, false) => {
                return Err(group(
                    "Group state must be provided when there is no group state change",
                ));
            }
            (Some(proof), false) if **proof != *self.group_state => {
                return Err(group("group state differs"));
            }
            _ => {}
        }

        let shared_key_must_be_omitted = self.has_group_state_change || self.has_shared_key_change;
        match (&state_proof.shared_key, shared_key_must_be_omitted) {
            (Some(_), true) => return Err(secret("Shared key state must be omitted")),
            (None, false) => return Err(secret("Shared key state must be provided")),
            (Some(proof), false) if **proof != *self.shared_key => {
                return Err(secret("shared key state differs"));
            }
            _ => {}
        }

        State::validate_group_state(&self.group_state)?;
        State::validate_shared_key(&self.shared_key, &self.group_state)?;
        Ok(())
    }

    fn apply_change(
        &mut self,
        change: &Change,
        public_key: &PublicKey,
        options: &ValidateOptions,
    ) -> Result<()> {
        let limit = options.permissions;
        match change {
            Change::Noop { .. } => Ok(()),
            Change::SetValue { key, value } => {
                self.has_set_value = true;
                if options.validate_state_hash {
                    let permissions = self.group_state.get_permissions(public_key, limit);
                    self.set_value(key, value, permissions)
                } else {
                    Ok(())
                }
            }
            Change::SetGroupState(group_state) => {
                self.has_group_state_change = true;
                let permissions = self.group_state.get_permissions(public_key, limit);
                self.set_group_state(group_state.clone(), permissions)?;
                // Права на сброс ключа — уже по новому составу.
                let permissions = self.group_state.get_permissions(public_key, limit);
                self.clear_shared_key(permissions)
            }
            Change::SetSharedKey(shared_key) => {
                self.has_shared_key_change = true;
                let permissions = self.group_state.get_permissions(public_key, limit);
                self.set_shared_key(shared_key.clone(), permissions)
            }
        }
    }

    fn apply(&mut self, block: &Block, options: &ValidateOptions) -> Result<()> {
        // Первый блок применяется к фиктивному блоку -1, у которого все права внешние.
        if block.height == 0 {
            if !self.group_state.is_empty() {
                return Err(Error::plain("Zero block applied to non-empty state"));
            }
            self.group_state = GroupState::genesis();
        }

        let signer = block
            .signature_public_key
            .or_else(|| self.group_state.participants.first().map(|p| p.public_key))
            .ok_or_else(|| Error::plain("Unknown public key"))?;

        if options.validate_signature {
            block.verify_signature(&signer)?;
        }

        self.reset_change_flags();
        for change in &block.changes {
            self.apply_change(change, &signer, options)?;
        }
        if !options.validate_state_hash {
            self.key_value_state = KeyValueState::from_hash(block.state_proof.kv_hash);
        }
        self.validate_state(&block.state_proof)
    }

    fn create_from_block(block: &Block) -> Result<State> {
        let key_value_state = KeyValueState::from_hash(block.state_proof.kv_hash);
        let mut group_state = None;
        let mut shared_key = None;
        if block.height == 0 {
            group_state = Some(GroupState::genesis());
        }
        let mut has_set_value = false;
        let mut has_group_state_change = false;
        let mut has_shared_key_change = false;
        for change in &block.changes {
            match change {
                Change::Noop { .. } => {}
                Change::SetValue { .. } => has_set_value = true,
                Change::SetGroupState(state) => {
                    group_state = Some(state.clone());
                    shared_key = Some(Arc::new(GroupSharedKey::default()));
                    has_group_state_change = true;
                }
                Change::SetSharedKey(key) => {
                    shared_key = Some(key.clone());
                    has_shared_key_change = true;
                }
            }
        }
        if let Some(state) = &block.state_proof.group_state {
            group_state = Some(state.clone());
        }
        if let Some(key) = &block.state_proof.shared_key {
            shared_key = Some(key.clone());
        }
        let group_state = group_state.ok_or_else(|| {
            Error::with(
                ErrorCode::InvalidBlockInvalidStateProofGroup,
                "no group state proof",
            )
        })?;
        let shared_key = shared_key.ok_or_else(|| {
            Error::with(
                ErrorCode::InvalidBlockInvalidStateProofSecret,
                "no shared key",
            )
        })?;
        let state = State {
            key_value_state,
            group_state,
            shared_key,
            has_set_value,
            has_shared_key_change,
            has_group_state_change,
        };
        state.validate_state(&block.state_proof)?;
        State::verify_participant_keys(&state.group_state, &GroupState::default())?;
        Ok(state)
    }
}

/// Цепочка: последний блок, его хеш и состояние.
#[derive(Clone, Debug)]
pub struct Blockchain {
    last_block: Block,
    last_block_hash: [u8; 32],
    state: State,
}

impl Default for Blockchain {
    fn default() -> Blockchain {
        Blockchain::create_empty()
    }
}

impl Blockchain {
    pub fn create_empty() -> Blockchain {
        Blockchain {
            last_block: Block::default(),
            last_block_hash: [0; 32],
            state: State::create_empty(),
        }
    }

    /// Цепочка, известная с блока `block` (его состояние берётся из доказательства).
    pub fn create_from_block(block: Block) -> Result<Blockchain> {
        if block.height < 0 {
            return Err(Error::with(ErrorCode::InvalidBlock, "negative height"));
        }
        let last_block_hash = block.calc_hash()?;
        let state = State::create_from_block(&block)?;
        Ok(Blockchain {
            last_block: block,
            last_block_hash,
            state,
        })
    }

    pub fn get_height(&self) -> i64 {
        self.last_block.height as i64
    }

    pub fn last_block(&self) -> &Block {
        &self.last_block
    }

    pub fn last_block_hash(&self) -> &[u8; 32] {
        &self.last_block_hash
    }

    pub fn state(&self) -> &State {
        &self.state
    }

    /// `build_block`: следующий блок с изменениями `changes`, подписанный `private_key`.
    pub fn build_block(&self, changes: Vec<Change>, private_key: &PrivateKey) -> Result<Block> {
        let public_key = private_key.public_key();
        let mut state = self.state.clone();
        if self.last_block.height == i32::MAX {
            return Err(Error::plain(
                "Blockchain::build_block: last block height is too high",
            ));
        }
        let height = self.last_block.height + 1;
        if height == 0 {
            state.group_state = GroupState::genesis();
        }

        let options = ValidateOptions {
            validate_state_hash: true,
            validate_signature: false,
            permissions: ALL_PERMISSIONS,
        };
        for change in &changes {
            state.apply_change(change, &public_key, &options)?;
        }

        let mut state_proof = StateProof {
            kv_hash: state.key_value_state.get_hash(),
            group_state: Some(state.group_state.clone()),
            shared_key: Some(state.shared_key.clone()),
        };
        state.reset_change_flags();
        for change in &changes {
            match change {
                Change::Noop { .. } => {}
                Change::SetValue { .. } => state.has_set_value = true,
                Change::SetGroupState(_) => {
                    state_proof.group_state = None;
                    state_proof.shared_key = None;
                    state.has_group_state_change = true;
                }
                Change::SetSharedKey(_) => {
                    state_proof.shared_key = None;
                    state.has_shared_key_change = true;
                }
            }
        }
        state.validate_state(&state_proof)?;

        let mut block = Block {
            signature: Signature::default(),
            prev_block_hash: self.last_block_hash,
            changes,
            height,
            state_proof,
            signature_public_key: Some(public_key),
        };
        block.sign_inplace(private_key)?;
        Ok(block)
    }

    /// `try_apply_block`: проверяет высоту, хеш предыдущего, подпись и изменения; при ошибке
    /// цепочка не меняется.
    pub fn try_apply_block(&mut self, block: Block, options: ValidateOptions) -> Result<()> {
        let height = self.get_height();
        if block.height as i64 != height + 1 || height == i32::MAX as i64 {
            return Err(Error::with(
                ErrorCode::InvalidBlockHeightMismatch,
                format!(
                    "new_block.height={} != 1 + last_block.height={}",
                    block.height, height
                ),
            ));
        }
        if block.prev_block_hash != self.last_block_hash {
            return Err(Error::code_only(ErrorCode::InvalidBlockHashMismatch));
        }
        let mut state = self.state.clone();
        state.apply(&block, &options)?;
        let hash = block.calc_hash()?;
        self.state = state;
        self.last_block_hash = hash;
        self.last_block = block;
        Ok(())
    }

    /// `set_value`: блок с одним изменением SetValue.
    pub fn set_value(&self, key: &[u8], value: &[u8], private_key: &PrivateKey) -> Result<Block> {
        self.build_block(
            vec![Change::SetValue {
                key: key.to_vec(),
                value: value.to_vec(),
            }],
            private_key,
        )
    }
}

/// Цепочка на стороне клиента: блоки приходят от сервера, хеш хранилища берётся на веру из
/// доказательства (`validate_state_hash = false`), подпись проверяется.
#[derive(Clone, Debug, Default)]
pub struct ClientBlockchain {
    blockchain: Blockchain,
    values: HashMap<[u8; 32], (i64, Vec<u8>)>,
}

impl ClientBlockchain {
    pub fn create_from_block(bytes: &[u8]) -> Result<ClientBlockchain> {
        let block = Block::from_tl_serialized(bytes)?;
        Ok(ClientBlockchain {
            blockchain: Blockchain::create_from_block(block)?,
            values: HashMap::new(),
        })
    }

    pub fn create_empty() -> ClientBlockchain {
        ClientBlockchain::default()
    }

    /// Применяет блок в локальном формате; возвращает его изменения.
    pub fn try_apply_block(&mut self, bytes: &[u8]) -> Result<Vec<Change>> {
        let block = Block::from_tl_serialized(bytes)?;
        let options = ValidateOptions {
            validate_signature: true,
            validate_state_hash: false,
            ..ValidateOptions::default()
        };
        let height = block.height as i64;
        let changes = block.changes.clone();
        self.blockchain.try_apply_block(block, options)?;
        for change in &changes {
            if let Change::SetValue { key, value } = change {
                let key = as_key(key)?;
                self.values.insert(key, (height, value.clone()));
            }
        }
        Ok(changes)
    }

    pub fn get_height(&self) -> i64 {
        self.blockchain.get_height()
    }

    pub fn get_last_block_hash(&self) -> [u8; 32] {
        self.blockchain.last_block_hash
    }

    pub fn get_previous_block_hash(&self) -> [u8; 32] {
        self.blockchain.last_block.prev_block_hash
    }

    pub fn get_group_shared_key(&self) -> &Arc<GroupSharedKey> {
        &self.blockchain.state.shared_key
    }

    pub fn get_group_state(&self) -> &Arc<GroupState> {
        &self.blockchain.state.group_state
    }

    pub fn inner(&self) -> &Blockchain {
        &self.blockchain
    }

    /// Блок в локальном формате.
    pub fn build_block(&self, changes: Vec<Change>, private_key: &PrivateKey) -> Result<Vec<u8>> {
        self.blockchain
            .build_block(changes, private_key)?
            .to_tl_serialized()
    }

    pub fn get_value(&self, key: &[u8]) -> Result<Vec<u8>> {
        let raw = as_key(key)?;
        if let Some((_, value)) = self.values.get(&raw) {
            return Ok(value.clone());
        }
        self.blockchain.state.key_value_state.get_value(key)
    }
}
