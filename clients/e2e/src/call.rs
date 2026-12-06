// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/Call.{h,cpp}; типы CallState/CallParticipant/CallVerification* и перевод состояния
// звонка в состояние группы — из td/e2e/e2e_api.{h,cpp}.
//
// KitsuLAN (Р366): в постквантовой группе заголовок участника шифруется гибридным секретом —
// X25519 эфемерного ключа, как в tde2e, и инкапсуляция ML-KEM к ключу участника (`kem`).
//
// Звонок: цепочка участников (блоки приходят от сервера), общий ключ, пересоздаваемый при каждом
// входе и выходе, шифрование пакетов с подписью отправителя и проверка из 4 эмодзи через
// обязательство и раскрытие случайных чисел.

use std::collections::{BTreeMap, BTreeSet, HashSet, VecDeque};
use std::sync::Arc;

use zeroize::Zeroizing;

use crate::blockchain::{
    Blockchain, Change, ClientBlockchain, GroupBroadcast, GroupParticipant, GroupSharedKey,
    GroupState, State, flags, from_server_to_local, tl_id,
};
use crate::crypto::{hmac_sha512, sha256};
use crate::error::{Error, ErrorCode, Result};
use crate::kem;
use crate::keys::{PrivateKey, PublicKey, Signature};
use crate::message_encryption::{decrypt_data, decrypt_header, encrypt_data, encrypt_header};
use crate::mnemonic::generate_verification_words;
use crate::rng::{Rng, random_array};
use crate::time::Timestamp;
use crate::tl::{TlReader, TlWriter};

/// Участник звонка в API tde2e (`tde2e_api::CallParticipant`), ключ — сами байты, а не номер.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CallParticipant {
    pub user_id: i64,
    pub public_key: PublicKey,
    pub permissions: i32,
}

impl CallParticipant {
    /// Участник для `call_create_self_add_block`: права всегда 3, версия 0 (как в e2e_api).
    pub fn to_self_participant(&self) -> GroupParticipant {
        GroupParticipant {
            user_id: self.user_id,
            flags: flags::ADD_USERS | flags::REMOVE_USERS,
            public_key: self.public_key,
            version: 0,
            kem: None,
        }
    }
}

/// Состав звонка в API tde2e (`tde2e_api::CallState`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CallState {
    pub height: i32,
    pub participants: Vec<CallParticipant>,
}

impl CallState {
    /// `KeyChain::to_group_state`: внешним — добавлять и удалять, правам участника — только
    /// эти два бита, версия 0.
    pub fn to_group_state(&self) -> GroupState {
        GroupState {
            participants: self
                .participants
                .iter()
                .map(|p| GroupParticipant {
                    user_id: p.user_id,
                    flags: p.permissions & 3,
                    public_key: p.public_key,
                    version: 0,
                    kem: None,
                })
                .collect(),
            external_permissions: flags::ADD_USERS | flags::REMOVE_USERS,
        }
    }

    /// `KeyChain::to_call_state`; высоту tde2e здесь не заполняет — она 0.
    pub fn from_group_state(group_state: &GroupState) -> CallState {
        CallState {
            height: 0,
            participants: group_state
                .participants
                .iter()
                .map(|p| CallParticipant {
                    user_id: p.user_id,
                    public_key: p.public_key,
                    permissions: p.flags & 3,
                })
                .collect(),
        }
    }
}

/// Состояние проверки: высота и, когда все раскрыли числа, `emoji_hash` (64 байта).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CallVerificationState {
    pub height: i32,
    pub emoji_hash: Option<Vec<u8>>,
}

impl CallVerificationState {
    /// Четыре эмодзи, как их показывает tdlib.
    pub fn emoji_fingerprints(&self) -> Option<[&'static str; 4]> {
        crate::emoji::emoji_fingerprints(self.emoji_hash.as_deref()?)
    }
}

/// 24 слова проверки для высоты (из хеша последнего блока).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CallVerificationWords {
    pub height: i32,
    pub words: Vec<String>,
}

/// Фаза проверки.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VerificationPhase {
    End,
    Commit,
    Reveal,
}

fn narrow_height(height: i64) -> Result<i32> {
    i32::try_from(height).map_err(|_| Error::plain("Blockchain height does not fit into int32"))
}

/// Цепочка рассылок проверки (`CallVerificationChain`): общая для клиента и сервера. Отметки
/// времени C++ (только для журнала) не перенесены.
#[derive(Clone, Debug)]
pub struct CallVerificationChain {
    state: VerificationPhase,
    verification_state: CallVerificationState,
    verification_words: CallVerificationWords,
    height: i32,
    last_block_hash: [u8; 32],
    participant_keys: BTreeMap<i64, PublicKey>,
    committed: BTreeMap<i64, [u8; 32]>,
    revealed: BTreeMap<i64, [u8; 32]>,
    user_id: i64,
    delay_allowed: bool,
    may_skip_signatures_validation: bool,
    delayed_broadcasts: BTreeMap<i32, Vec<GroupBroadcast>>,
}

impl Default for CallVerificationChain {
    fn default() -> CallVerificationChain {
        CallVerificationChain {
            state: VerificationPhase::End,
            verification_state: CallVerificationState::default(),
            verification_words: CallVerificationWords::default(),
            height: -1,
            last_block_hash: [0; 32],
            participant_keys: BTreeMap::new(),
            committed: BTreeMap::new(),
            revealed: BTreeMap::new(),
            user_id: 0,
            delay_allowed: false,
            may_skip_signatures_validation: false,
            delayed_broadcasts: BTreeMap::new(),
        }
    }
}

impl CallVerificationChain {
    pub fn new() -> CallVerificationChain {
        CallVerificationChain::default()
    }

    pub fn get_state(&self) -> VerificationPhase {
        self.state
    }

    pub fn set_user_id(&mut self, user_id: i64) {
        self.user_id = user_id;
    }

    /// Рассылки с будущей высоты откладываются, а не отвергаются (так у клиента).
    pub fn allow_delay(&mut self) {
        self.delay_allowed = true;
    }

    pub fn skip_signatures_validation(&mut self) {
        self.may_skip_signatures_validation = true;
    }

    pub fn get_verification_state(&self) -> CallVerificationState {
        self.verification_state.clone()
    }

    pub fn get_verification_words(&self) -> CallVerificationWords {
        self.verification_words.clone()
    }

    /// Новый блок: начинается фаза обязательств для его высоты.
    pub fn on_new_main_block(&mut self, blockchain: &Blockchain) -> Result<()> {
        let height = narrow_height(blockchain.get_height())?;
        if height <= self.height {
            return Err(Error::plain("Verification chain height must grow"));
        }
        let group_state = blockchain.state().group_state();
        let participant_keys: BTreeMap<i64, PublicKey> = group_state
            .participants
            .iter()
            .map(|p| (p.user_id, p.public_key))
            .collect();
        if participant_keys.len() != group_state.participants.len() {
            return Err(Error::plain("Duplicate user_id in group state"));
        }

        self.state = VerificationPhase::Commit;
        self.height = height;
        self.last_block_hash = *blockchain.last_block_hash();
        self.verification_state = CallVerificationState {
            height,
            emoji_hash: None,
        };
        self.verification_words = CallVerificationWords {
            height,
            words: generate_verification_words(&self.last_block_hash),
        };
        self.committed.clear();
        self.revealed.clear();
        self.participant_keys = participant_keys;

        // Отложенные рассылки этой высоты; ошибки в них tde2e только пишет в журнал. Рассылки
        // прошлых высот уже не понадобятся — в C++ они просто остаются в памяти.
        let mut later = self.delayed_broadcasts.split_off(&height);
        let current = later.remove(&height);
        self.delayed_broadcasts = later;
        for broadcast in current.into_iter().flatten() {
            let _ = self.process_broadcast(&broadcast);
        }
        Ok(())
    }

    /// Рассылка в локальном формате. Старые пропускаются, будущие откладываются (если можно).
    pub fn try_apply_block(&mut self, message: &[u8]) -> Result<()> {
        let broadcast = GroupBroadcast::from_bytes(message)?;
        let chain_height = broadcast.chain_height();
        if chain_height < self.height {
            return Ok(());
        }
        if chain_height > self.height {
            if !self.delay_allowed {
                return Err(Error::with(
                    ErrorCode::InvalidBroadcastInFuture,
                    format!("broadcast_height={} height={}", chain_height, self.height),
                ));
            }
            self.delayed_broadcasts
                .entry(chain_height)
                .or_default()
                .push(broadcast);
            return Ok(());
        }
        self.process_broadcast(&broadcast)
    }

    fn process_broadcast(&mut self, broadcast: &GroupBroadcast) -> Result<()> {
        if *broadcast.chain_hash() != self.last_block_hash {
            return Err(Error::code_only(
                ErrorCode::InvalidBroadcastInvalidBlockHash,
            ));
        }
        match broadcast {
            GroupBroadcast::NonceCommit {
                user_id,
                nonce_hash,
                ..
            } => self.process_commit(broadcast, *user_id, nonce_hash),
            GroupBroadcast::NonceReveal { user_id, nonce, .. } => {
                self.process_reveal(broadcast, *user_id, nonce)
            }
        }
    }

    fn checked_sender(&self, broadcast: &GroupBroadcast, user_id: i64) -> Result<()> {
        let public_key = self
            .participant_keys
            .get(&user_id)
            .ok_or_else(|| Error::code_only(ErrorCode::InvalidBroadcastUnknownUserId))?;
        if !self.may_skip_signatures_validation {
            broadcast.verify_signature(public_key)?;
        }
        Ok(())
    }

    fn process_commit(
        &mut self,
        broadcast: &GroupBroadcast,
        user_id: i64,
        nonce_hash: &[u8; 32],
    ) -> Result<()> {
        if self.state != VerificationPhase::Commit {
            return Err(Error::code_only(ErrorCode::InvalidBroadcastNotInCommit));
        }
        self.checked_sender(broadcast, user_id)?;
        if self.committed.contains_key(&user_id) {
            return Err(Error::code_only(ErrorCode::InvalidBroadcastAlreadyApplied));
        }
        self.committed.insert(user_id, *nonce_hash);
        if self.committed.len() == self.participant_keys.len() {
            self.state = VerificationPhase::Reveal;
        }
        Ok(())
    }

    fn process_reveal(
        &mut self,
        broadcast: &GroupBroadcast,
        user_id: i64,
        nonce: &[u8; 32],
    ) -> Result<()> {
        if self.state != VerificationPhase::Reveal {
            return Err(Error::code_only(ErrorCode::InvalidBroadcastNotInReveal));
        }
        self.checked_sender(broadcast, user_id)?;
        if self.revealed.contains_key(&user_id) {
            return Err(Error::code_only(ErrorCode::InvalidBroadcastAlreadyApplied));
        }
        let expected_nonce_hash = self
            .committed
            .get(&user_id)
            .ok_or_else(|| Error::code_only(ErrorCode::InvalidBroadcastInvalidReveal))?;
        if sha256(nonce) != *expected_nonce_hash {
            return Err(Error::code_only(ErrorCode::InvalidBroadcastInvalidReveal));
        }
        self.revealed.insert(user_id, *nonce);

        if self.revealed.len() == self.participant_keys.len() {
            let mut nonces: Vec<[u8; 32]> = self.revealed.values().copied().collect();
            nonces.sort();
            let full_nonce: Vec<u8> = nonces.concat();
            self.verification_state.emoji_hash =
                Some(hmac_sha512(&full_nonce, &self.last_block_hash).to_vec());
            self.state = VerificationPhase::End;
        }
        Ok(())
    }
}

/// Шифрование пакетов звонка (`CallEncryption`): ключи эпох (по одной на высоту цепочки),
/// номера пакетов по каналам и защита от повтора.
pub struct CallEncryption {
    user_id: i64,
    private_key: PrivateKey,
    seqno: BTreeMap<i32, u32>,
    epochs: BTreeMap<i32, EpochInfo>,
    epoch_by_hash: BTreeMap<[u8; 32], i32>,
    epochs_to_forget: VecDeque<(Timestamp, i32)>,
    seen: BTreeMap<(PublicKey, i32), BTreeSet<u32>>,
}

struct EpochInfo {
    epoch_hash: [u8; 32],
    secret: Zeroizing<Vec<u8>>,
    group_state: Arc<GroupState>,
}

/// Через сколько старый ключ эпохи забывается (`FORGET_EPOCH_DELAY`, 10 с).
pub const FORGET_EPOCH_DELAY_MS: u64 = 10_000;
/// Сколько эпох держится одновременно (`MAX_ACTIVE_EPOCHS`).
pub const MAX_ACTIVE_EPOCHS: usize = 15;
/// Окно защиты от повтора по каждому отправителю и каналу.
const SEEN_WINDOW: u32 = 1024;

fn magic(id: i32) -> [u8; 4] {
    id.to_le_bytes()
}

impl CallEncryption {
    pub fn new(user_id: i64, private_key: PrivateKey) -> CallEncryption {
        CallEncryption {
            user_id,
            private_key,
            seqno: BTreeMap::new(),
            epochs: BTreeMap::new(),
            epoch_by_hash: BTreeMap::new(),
            epochs_to_forget: VecDeque::new(),
            seen: BTreeMap::new(),
        }
    }

    pub fn add_shared_key(
        &mut self,
        epoch: i32,
        epoch_hash: [u8; 32],
        key: Zeroizing<Vec<u8>>,
        group_state: Arc<GroupState>,
        now: Timestamp,
    ) -> Result<()> {
        self.sync(now);
        let own = group_state.get_participant_by_key(&self.private_key.public_key())?;
        if own.user_id != self.user_id {
            return Err(Error::plain("Wrong user identifier in state"));
        }
        if self.epochs.contains_key(&epoch) {
            // В C++ это CHECK.
            return Err(Error::plain("Epoch is already added"));
        }
        self.epoch_by_hash.insert(epoch_hash, epoch);
        self.epochs.insert(
            epoch,
            EpochInfo {
                epoch_hash,
                secret: key,
                group_state,
            },
        );
        Ok(())
    }

    /// Ключ эпохи забывается через `FORGET_EPOCH_DELAY_MS` (или раньше, если эпох больше
    /// `MAX_ACTIVE_EPOCHS`).
    pub fn forget_shared_key(&mut self, epoch: i32, _epoch_hash: [u8; 32], now: Timestamp) {
        self.sync(now);
        self.epochs_to_forget
            .push_back((now.after_millis(FORGET_EPOCH_DELAY_MS), epoch));
    }

    fn sync(&mut self, now: Timestamp) {
        while let Some(&(at, epoch)) = self.epochs_to_forget.front() {
            if !(at.is_in_past(now) || self.epochs.len() > MAX_ACTIVE_EPOCHS) {
                break;
            }
            if let Some(info) = self.epochs.remove(&epoch) {
                self.epoch_by_hash.remove(&info.epoch_hash);
            }
            self.epochs_to_forget.pop_front();
        }
    }

    fn validate_channel_id(channel_id: i32) -> Result<()> {
        if !(0..=1023).contains(&channel_id) {
            return Err(Error::code_only(ErrorCode::InvalidCallChannelId));
        }
        Ok(())
    }

    /// Пакет: открытый префикс ‖ голова (число эпох, хеши эпох) ‖ зашифрованные для каждой эпохи
    /// одноразовые ключи ‖ шифротекст с подписью ‖ длина префикса (4 байта LE).
    pub fn encrypt(
        &mut self,
        channel_id: i32,
        data: &[u8],
        unencrypted_header_length: usize,
        rng: &mut dyn Rng,
        now: Timestamp,
    ) -> Result<Vec<u8>> {
        self.sync(now);
        if unencrypted_header_length > data.len() || unencrypted_header_length >= (1 << 16) {
            return Err(Error::plain("Unencrypted header length is too large"));
        }
        let (unencrypted_prefix, decrypted_data) = data.split_at(unencrypted_header_length);
        if self.epochs.is_empty() {
            return Err(Error::code_only(ErrorCode::EncryptUnknownEpoch));
        }

        let mut header_a = TlWriter::new();
        header_a.store_i32(self.epochs.len() as i32);
        for epoch in self.epochs.values() {
            header_a.store_raw(&epoch.epoch_hash);
        }
        let header_a = header_a.finish()?;

        let one_time_secret = Zeroizing::new(random_array::<32>(rng));
        let mut unencrypted_part = header_a.clone();
        unencrypted_part.extend_from_slice(unencrypted_prefix);
        let encrypted_packet = self.encrypt_packet_with_secret(
            channel_id,
            &unencrypted_part,
            decrypted_data,
            &one_time_secret[..],
            rng,
        )?;

        let mut out = Vec::with_capacity(
            unencrypted_prefix.len()
                + header_a.len()
                + 32 * self.epochs.len()
                + encrypted_packet.len()
                + 4,
        );
        out.extend_from_slice(unencrypted_prefix);
        out.extend_from_slice(&header_a);
        for epoch in self.epochs.values() {
            out.extend_from_slice(&encrypt_header(
                &one_time_secret[..],
                &encrypted_packet,
                &epoch.secret,
            )?);
        }
        out.extend_from_slice(&encrypted_packet);
        out.extend_from_slice(&(unencrypted_header_length as u32).to_le_bytes());
        Ok(out)
    }

    fn encrypt_packet_with_secret(
        &mut self,
        channel_id: i32,
        unencrypted_part: &[u8],
        packet: &[u8],
        one_time_secret: &[u8],
        rng: &mut dyn Rng,
    ) -> Result<Vec<u8>> {
        CallEncryption::validate_channel_id(channel_id)?;
        let seqno = self.seqno.entry(channel_id).or_insert(0);
        if *seqno == u32::MAX {
            return Err(Error::plain("Seqno overflow"));
        }
        *seqno += 1;
        let seqno = *seqno;

        let mut payload = Zeroizing::new(Vec::with_capacity(8 + packet.len()));
        payload.extend_from_slice(&channel_id.to_le_bytes());
        payload.extend_from_slice(&seqno.to_le_bytes());
        payload.extend_from_slice(packet);

        let mut extra = Vec::with_capacity(4 + unencrypted_part.len());
        extra.extend_from_slice(&magic(tl_id::CALL_PACKET));
        extra.extend_from_slice(unencrypted_part);
        let encrypted = encrypt_data(&payload, one_time_secret, &extra, rng)?;

        let mut to_sign = Vec::with_capacity(36);
        to_sign.extend_from_slice(&magic(tl_id::CALL_PACKET_LARGE_MSG_ID));
        to_sign.extend_from_slice(&encrypted.large_msg_id);
        let signature = self.private_key.sign(&to_sign);

        let mut out = encrypted.data;
        out.extend_from_slice(signature.as_bytes());
        Ok(out)
    }

    /// Расшифровка пакета участника `expected_user_id`. Номер канала внутри пакета tde2e пока не
    /// сверяет с `expected_channel_id` — здесь так же.
    pub fn decrypt(
        &mut self,
        expected_user_id: i64,
        expected_channel_id: i32,
        packet: &[u8],
        now: Timestamp,
    ) -> Result<Vec<u8>> {
        self.sync(now);
        if packet.len() < 4 {
            return Err(Error::plain("Packet too small"));
        }
        let (body, trailer) = packet.split_at(packet.len() - 4);
        let mut prefix_len = [0u8; 4];
        prefix_len.copy_from_slice(trailer);
        let unencrypted_prefix_size = u32::from_le_bytes(prefix_len) as usize;
        if unencrypted_prefix_size > body.len() || unencrypted_prefix_size >= (1 << 16) {
            return Err(Error::plain("Unencrypted prefix size is too large"));
        }
        let (unencrypted_prefix, encrypted_data) = body.split_at(unencrypted_prefix_size);

        if expected_user_id == self.user_id {
            return Err(Error::plain("Packet is encrypted by us"));
        }
        let mut r = TlReader::new(encrypted_data);
        let head = r.fetch_u32()?;
        let epochs_n = (head & 0xff) as usize;
        let version = (head >> 8) & 0xff;
        let reserved = head >> 16;
        if version != 0 {
            return Err(Error::plain("Unsupported protocol version"));
        }
        if reserved != 0 {
            return Err(Error::plain("Reserved part of head is not zero"));
        }
        if epochs_n > MAX_ACTIVE_EPOCHS {
            return Err(Error::plain("Too many active epochs"));
        }
        let mut epoch_hashes = Vec::with_capacity(epochs_n);
        for _ in 0..epochs_n {
            epoch_hashes.push(r.fetch_u256()?);
        }
        let unencrypted_header = &encrypted_data[..r.consumed()];
        let mut encrypted_headers = Vec::with_capacity(epochs_n);
        for _ in 0..epochs_n {
            encrypted_headers.push(r.fetch_raw(32)?);
        }
        let encrypted_packet = r.fetch_raw(r.left_len())?;
        r.fetch_end()?;

        for (epoch_hash, encrypted_header) in epoch_hashes.iter().zip(encrypted_headers) {
            let Some(epoch) = self.epoch_by_hash.get(epoch_hash) else {
                continue;
            };
            let Some(info) = self.epochs.get(epoch) else {
                continue;
            };
            let one_time_secret = decrypt_header(encrypted_header, encrypted_packet, &info.secret)?;
            let group_state = info.group_state.clone();
            return self.decrypt_packet_with_secret(
                expected_user_id,
                expected_channel_id,
                unencrypted_header,
                unencrypted_prefix,
                encrypted_packet,
                &one_time_secret[..],
                &group_state,
            );
        }
        Err(Error::code_only(ErrorCode::DecryptUnknownEpoch))
    }

    #[allow(clippy::too_many_arguments)]
    fn decrypt_packet_with_secret(
        &mut self,
        expected_user_id: i64,
        _expected_channel_id: i32,
        unencrypted_header: &[u8],
        unencrypted_prefix: &[u8],
        encrypted_packet: &[u8],
        one_time_secret: &[u8],
        group_state: &GroupState,
    ) -> Result<Vec<u8>> {
        let public_key = group_state.get_participant(expected_user_id)?.public_key;
        if encrypted_packet.len() < 64 {
            return Err(Error::plain("Not enough encryption data"));
        }
        let (encrypted, signature) = encrypted_packet.split_at(encrypted_packet.len() - 64);
        let signature = Signature::from_slice(signature)?;

        let mut extra = Vec::with_capacity(4 + unencrypted_header.len() + unencrypted_prefix.len());
        extra.extend_from_slice(&magic(tl_id::CALL_PACKET));
        extra.extend_from_slice(unencrypted_header);
        extra.extend_from_slice(unencrypted_prefix);
        let decrypted = decrypt_data(encrypted, one_time_secret, &extra)?;

        let mut to_verify = Vec::with_capacity(36);
        to_verify.extend_from_slice(&magic(tl_id::CALL_PACKET_LARGE_MSG_ID));
        to_verify.extend_from_slice(&decrypted.large_msg_id);
        public_key.verify(&to_verify, &signature)?;

        let mut r = TlReader::new(&decrypted.data);
        let channel_id = r.fetch_i32()?;
        CallEncryption::validate_channel_id(channel_id)?;
        let seqno = r.fetch_u32()?;
        let result = r.fetch_raw(r.left_len())?;
        r.fetch_end()?;

        self.check_not_seen(&public_key, channel_id, seqno)?;
        self.mark_as_seen(&public_key, channel_id, seqno);

        let mut out = Vec::with_capacity(unencrypted_prefix.len() + result.len());
        out.extend_from_slice(unencrypted_prefix);
        out.extend_from_slice(result);
        Ok(out)
    }

    fn check_not_seen(
        &mut self,
        public_key: &PublicKey,
        channel_id: i32,
        seqno: u32,
    ) -> Result<()> {
        let seen = self.seen.entry((*public_key, channel_id)).or_default();
        let Some(&first) = seen.first() else {
            return Ok(());
        };
        if seqno < first {
            return Err(Error::plain("Message is too old"));
        }
        if seen.contains(&seqno) {
            return Err(Error::plain("Message is already processed"));
        }
        Ok(())
    }

    fn mark_as_seen(&mut self, public_key: &PublicKey, channel_id: i32, seqno: u32) {
        let seen = self.seen.entry((*public_key, channel_id)).or_default();
        seen.insert(seqno);
        // Сложение по модулю 2^32, как у uint32 в C++.
        while let Some(&first) = seen.first() {
            if seen.len() > SEEN_WINDOW as usize || first.wrapping_add(SEEN_WINDOW) < seqno {
                seen.pop_first();
            } else {
                break;
            }
        }
    }
}

/// Проверка звонка со стороны участника (`CallVerification`): на каждый блок — своё
/// обязательство, после всех обязательств — раскрытие.
pub struct CallVerification {
    user_id: i64,
    private_key: PrivateKey,
    chain: CallVerificationChain,
    pending_outbound_messages: Vec<Vec<u8>>,
    sent_reveal: bool,
    height: i32,
    last_block_hash: [u8; 32],
    nonce: Zeroizing<[u8; 32]>,
}

impl CallVerification {
    pub fn create(
        user_id: i64,
        private_key: PrivateKey,
        blockchain: &Blockchain,
        rng: &mut dyn Rng,
    ) -> Result<CallVerification> {
        let mut chain = CallVerificationChain::new();
        chain.allow_delay();
        chain.set_user_id(user_id);
        let mut result = CallVerification {
            user_id,
            private_key,
            chain,
            pending_outbound_messages: Vec::new(),
            sent_reveal: false,
            height: -1,
            last_block_hash: [0; 32],
            nonce: Zeroizing::new([0; 32]),
        };
        result.on_new_main_block(blockchain, rng)?;
        Ok(result)
    }

    pub fn on_new_main_block(&mut self, blockchain: &Blockchain, rng: &mut dyn Rng) -> Result<()> {
        let nonce = Zeroizing::new(random_array::<32>(rng));
        let nonce_hash = sha256(&nonce[..]);
        let height = narrow_height(blockchain.get_height())?;
        let last_block_hash = *blockchain.last_block_hash();
        let mut commit = GroupBroadcast::NonceCommit {
            signature: Signature::default(),
            user_id: self.user_id,
            chain_height: height,
            chain_hash: last_block_hash,
            nonce_hash,
        };
        commit.sign_inplace(&self.private_key)?;
        let commit = commit.to_bytes()?;

        self.height = height;
        self.last_block_hash = last_block_hash;
        self.nonce = nonce;
        self.sent_reveal = false;
        self.pending_outbound_messages = vec![commit];
        self.chain.on_new_main_block(blockchain)
    }

    pub fn get_verification_state(&self) -> CallVerificationState {
        self.chain.get_verification_state()
    }

    pub fn get_verification_words(&self) -> CallVerificationWords {
        self.chain.get_verification_words()
    }

    /// Сообщения для рассылки (локальный формат); сервер отдаёт их другим с номером
    /// конструктора +1.
    pub fn pull_outbound_messages(&mut self) -> Vec<Vec<u8>> {
        core::mem::take(&mut self.pending_outbound_messages)
    }

    /// Рассылка в локальном формате.
    pub fn receive_inbound_message(&mut self, message: &[u8]) -> Result<()> {
        self.chain.try_apply_block(message)?;
        if self.chain.get_state() == VerificationPhase::Reveal && !self.sent_reveal {
            self.sent_reveal = true;
            let mut reveal = GroupBroadcast::NonceReveal {
                signature: Signature::default(),
                user_id: self.user_id,
                chain_height: self.height,
                chain_hash: self.last_block_hash,
                nonce: *self.nonce,
            };
            reveal.sign_inplace(&self.private_key)?;
            // В C++ здесь CHECK, что обязательство уже забрано; здесь раскрытие просто
            // становится в очередь за ним.
            self.pending_outbound_messages.push(reveal.to_bytes()?);
        }
        Ok(())
    }
}

/// Запрет двух звонков с одним ключом (в tde2e — глобальное множество в `Call::create`). Ядро
/// без глобального состояния: реестр держит потребитель, один на процесс или воркер.
#[derive(Clone, Debug, Default)]
pub struct CallKeyRegistry {
    used: HashSet<PublicKey>,
}

impl CallKeyRegistry {
    pub fn register(&mut self, public_key: &PublicKey) -> Result<()> {
        if !self.used.insert(*public_key) {
            return Err(Error::code_only(ErrorCode::CallKeyAlreadyUsed));
        }
        Ok(())
    }
}

/// Звонок участника (`Call`). Блоки и рассылки от сервера — в серверном формате; блоки и
/// рассылки, которые звонок создаёт сам, — в локальном.
pub struct Call {
    status: Option<Error>,
    user_id: i64,
    private_key: PrivateKey,
    blockchain: ClientBlockchain,
    call_verification: CallVerification,
    call_encryption: CallEncryption,
    group_shared_key: Zeroizing<Vec<u8>>,
}

impl Call {
    /// Нулевой блок звонка (локальный формат).
    pub fn create_zero_block(
        private_key: &PrivateKey,
        group_state: Arc<GroupState>,
        rng: &mut dyn Rng,
    ) -> Result<Vec<u8>> {
        let blockchain = ClientBlockchain::create_empty();
        let changes = Call::make_changes_for_new_state(group_state, rng)?;
        blockchain.build_block(changes, private_key)
    }

    /// Блок, которым участник сам входит в звонок после блока `previous_block` (серверный
    /// формат); участник с тем же user_id заменяется.
    pub fn create_self_add_block(
        private_key: &PrivateKey,
        previous_block: &[u8],
        self_participant: &GroupParticipant,
        rng: &mut dyn Rng,
    ) -> Result<Vec<u8>> {
        let previous = from_server_to_local(previous_block.to_vec())?;
        let blockchain = ClientBlockchain::create_from_block(&previous)?;
        let mut state = (**blockchain.get_group_state()).clone();
        state
            .participants
            .retain(|p| p.user_id != self_participant.user_id);
        state.participants.push(self_participant.clone());
        let changes = Call::make_changes_for_new_state(Arc::new(state), rng)?;
        blockchain.build_block(changes, private_key)
    }

    /// Звонок с последнего блока `last_block` (серверный формат).
    pub fn create(
        user_id: i64,
        private_key: PrivateKey,
        last_block: &[u8],
        rng: &mut dyn Rng,
        now: Timestamp,
    ) -> Result<Call> {
        let last_block = from_server_to_local(last_block.to_vec())?;
        let blockchain = ClientBlockchain::create_from_block(&last_block)?;
        let call_verification =
            CallVerification::create(user_id, private_key.clone(), blockchain.inner(), rng)?;
        let mut call = Call {
            status: None,
            user_id,
            call_encryption: CallEncryption::new(user_id, private_key.clone()),
            private_key,
            blockchain,
            call_verification,
            group_shared_key: Zeroizing::new(Vec::new()),
        };
        call.update_group_shared_key(now)?;
        Ok(call)
    }

    /// Изменения для нового состава: состав и новый общий ключ, зашифрованный для каждого
    /// участника через одноразовый ключ и X25519 с эфемерным ключом; в постквантовой группе
    /// (Р366) секрет заголовка — ещё и от инкапсуляции ML-KEM к ключу участника.
    pub fn make_changes_for_new_state(
        group_state: Arc<GroupState>,
        rng: &mut dyn Rng,
    ) -> Result<Vec<Change>> {
        let e_private_key = PrivateKey::generate(rng);
        let ek = e_private_key.public_key();
        let group_shared_key = Zeroizing::new(random_array::<32>(rng));
        let one_time_secret = Zeroizing::new(random_array::<32>(rng));
        let encrypted_group_shared_key =
            encrypt_data(&group_shared_key[..], &one_time_secret[..], &[], rng)?.data;

        let post_quantum = group_state.is_post_quantum();
        if post_quantum {
            // Ключ ML-KEM не того размера — ошибка состава, как при проверке блока, а не
            // инкапсуляции.
            State::validate_group_state(&group_state)?;
        }
        let count = group_state.participants.len();
        let mut dest_user_id = Vec::with_capacity(count);
        let mut dest_header = Vec::with_capacity(count);
        let mut dest_kem_ciphertext = Vec::with_capacity(if post_quantum { count } else { 0 });
        for participant in &group_state.participants {
            let mut shared_key = e_private_key.compute_shared_secret(&participant.public_key)?;
            if let (true, Some(participant_kem)) = (post_quantum, &participant.kem) {
                let (ciphertext, kem_secret) = kem::encapsulate(&participant_kem.public_key, rng)?;
                shared_key = kem::combine(&kem_secret, &shared_key, &ek, &participant.public_key);
                dest_kem_ciphertext.push(ciphertext);
            }
            dest_user_id.push(participant.user_id);
            let header = encrypt_header(
                &one_time_secret[..],
                &encrypted_group_shared_key,
                &shared_key[..],
            )?;
            dest_header.push(header.to_vec());
        }
        let shared_key = GroupSharedKey {
            ek,
            encrypted_shared_key: encrypted_group_shared_key,
            dest_user_id,
            dest_header,
            dest_kem_ciphertext,
        };
        Ok(vec![
            Change::SetGroupState(group_state),
            Change::SetSharedKey(Arc::new(shared_key)),
        ])
    }

    /// Блок смены состава (локальный формат).
    pub fn build_change_state(
        &self,
        new_group_state: Arc<GroupState>,
        rng: &mut dyn Rng,
    ) -> Result<Vec<u8>> {
        self.get_status()?;
        let changes = Call::make_changes_for_new_state(new_group_state, rng)?;
        self.blockchain.build_block(changes, &self.private_key)
    }

    /// `call_create_change_state_block` из e2e_api.
    pub fn create_change_state_block(
        &self,
        new_state: &CallState,
        rng: &mut dyn Rng,
    ) -> Result<Vec<u8>> {
        self.build_change_state(Arc::new(new_state.to_group_state()), rng)
    }

    pub fn get_status(&self) -> Result<()> {
        match &self.status {
            Some(err) => Err(Error::with(ErrorCode::CallFailed, err.message())),
            None => Ok(()),
        }
    }

    pub fn get_height(&self) -> Result<i32> {
        self.get_status()?;
        narrow_height(self.blockchain.get_height())
    }

    pub fn get_group_state(&self) -> Result<Arc<GroupState>> {
        self.get_status()?;
        Ok(self.blockchain.get_group_state().clone())
    }

    /// `call_get_state` из e2e_api.
    pub fn get_state(&self) -> Result<CallState> {
        Ok(CallState::from_group_state(&*self.get_group_state()?))
    }

    /// Текущий общий ключ (`call_export_shared_key`).
    pub fn shared_key(&self) -> Result<Zeroizing<Vec<u8>>> {
        self.get_status()?;
        Ok(self.group_shared_key.clone())
    }

    /// Хеш последнего блока — он же хеш эпохи текущего ключа. KitsuLAN: шифрование кадров живёт в
    /// воркере отдельным `CallEncryption`, ему нужны эпоха, её хеш, ключ и состав.
    pub fn last_block_hash(&self) -> Result<[u8; 32]> {
        self.get_status()?;
        Ok(self.blockchain.get_last_block_hash())
    }

    /// Блок от сервера (серверный формат). Ошибка применения ломает звонок навсегда, как в
    /// tde2e: дальше все методы возвращают `CallFailed`.
    pub fn apply_block(
        &mut self,
        server_block: &[u8],
        rng: &mut dyn Rng,
        now: Timestamp,
    ) -> Result<()> {
        self.get_status()?;
        let block = from_server_to_local(server_block.to_vec())?;
        if let Err(err) = self.do_apply_block(&block, rng, now) {
            self.status = Some(err);
        }
        self.get_status()
    }

    fn do_apply_block(&mut self, block: &[u8], rng: &mut dyn Rng, now: Timestamp) -> Result<()> {
        self.blockchain.try_apply_block(block)?;
        self.call_verification
            .on_new_main_block(self.blockchain.inner(), rng)?;
        self.update_group_shared_key(now)
    }

    fn decrypt_shared_key(&self) -> Result<Zeroizing<Vec<u8>>> {
        let shared = self.blockchain.get_group_shared_key();
        let post_quantum = self.blockchain.get_group_state().is_post_quantum();
        for (i, user_id) in shared.dest_user_id.iter().enumerate() {
            if *user_id != self.user_id {
                continue;
            }
            let header = shared
                .dest_header
                .get(i)
                .ok_or_else(|| Error::plain("Missing header in group_shared_key"))?;
            let mut secret = self.private_key.compute_shared_secret(&shared.ek)?;
            if post_quantum {
                let ciphertext = shared
                    .dest_kem_ciphertext
                    .get(i)
                    .ok_or_else(|| Error::plain("Missing KEM ciphertext in group_shared_key"))?;
                let kem_secret = kem::decapsulate(&self.private_key, ciphertext)?;
                secret = kem::combine(
                    &kem_secret,
                    &secret,
                    &shared.ek,
                    &self.private_key.public_key(),
                );
            }
            let one_time_secret =
                decrypt_header(header, &shared.encrypted_shared_key, &secret[..])?;
            let decrypted = decrypt_data(&shared.encrypted_shared_key, &one_time_secret[..], &[])?;
            if decrypted.data.len() != 32 {
                return Err(Error::plain("Invalid shared key (size != 32)"));
            }
            return Ok(decrypted.data);
        }
        Err(Error::plain("Could not find user_id in group_shared_key"))
    }

    fn update_group_shared_key(&mut self, now: Timestamp) -> Result<()> {
        // Старый ключ сбрасывается сразу, чтобы при ошибке ниже он не остался действующим.
        self.group_shared_key = Zeroizing::new(Vec::new());
        let height = self.blockchain.get_height();
        self.call_encryption.forget_shared_key(
            narrow_height(height - 1)?,
            self.blockchain.get_previous_block_hash(),
            now,
        );

        let group_state = self.blockchain.get_group_state().clone();
        let participant = group_state
            .get_participant_by_key(&self.private_key.public_key())
            .map_err(|_| Error::code_only(ErrorCode::InvalidCallGroupStateNotParticipant))?;
        if participant.user_id != self.user_id {
            return Err(Error::code_only(
                ErrorCode::InvalidCallGroupStateWrongUserId,
            ));
        }

        let mut key = self.decrypt_shared_key()?;
        let last_block_hash = self.blockchain.get_last_block_hash();
        if group_state.version() >= 1 {
            let mac = Zeroizing::new(hmac_sha512(&key, &last_block_hash));
            key = Zeroizing::new(mac[..32].to_vec());
        }
        self.group_shared_key = key.clone();
        self.call_encryption.add_shared_key(
            narrow_height(height)?,
            last_block_hash,
            key,
            group_state,
            now,
        )
    }

    pub fn encrypt(
        &mut self,
        channel_id: i32,
        data: &[u8],
        unencrypted_prefix_size: usize,
        rng: &mut dyn Rng,
        now: Timestamp,
    ) -> Result<Vec<u8>> {
        self.get_status()?;
        self.call_encryption
            .encrypt(channel_id, data, unencrypted_prefix_size, rng, now)
    }

    pub fn decrypt(
        &mut self,
        user_id: i64,
        channel_id: i32,
        data: &[u8],
        now: Timestamp,
    ) -> Result<Vec<u8>> {
        self.get_status()?;
        self.call_encryption.decrypt(user_id, channel_id, data, now)
    }

    pub fn pull_outbound_messages(&mut self) -> Result<Vec<Vec<u8>>> {
        self.get_status()?;
        Ok(self.call_verification.pull_outbound_messages())
    }

    pub fn get_verification_state(&self) -> Result<CallVerificationState> {
        self.get_status()?;
        Ok(self.call_verification.get_verification_state())
    }

    pub fn get_verification_words(&self) -> Result<CallVerificationWords> {
        self.get_status()?;
        Ok(self.call_verification.get_verification_words())
    }

    /// Рассылка от сервера (серверный формат). Ошибка здесь звонок не ломает.
    pub fn receive_inbound_message(&mut self, message: &[u8]) -> Result<CallVerificationState> {
        self.get_status()?;
        let message = from_server_to_local(message.to_vec())?;
        self.call_verification.receive_inbound_message(&message)?;
        self.get_verification_state()
    }

    pub fn user_id(&self) -> i64 {
        self.user_id
    }

    pub fn public_key(&self) -> PublicKey {
        self.private_key.public_key()
    }
}
