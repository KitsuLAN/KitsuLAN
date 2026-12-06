// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0) —
// часть, нужная групповым звонкам; карта файлов — в clients/NOTICE.md.

//! Сквозное шифрование звонков KitsuLAN по модели Telegram (Ш7д, Р324/Р325): перенос tde2e,
//! совместимый с C++ байт в байт, и постквантовое расширение (Р366): группа с ключами ML-KEM-768
//! получает ключ гибридно — X25519 и ML-KEM; такие блоки tde2e уже не разберёт.
//!
//! - [`keys`] — ключи Ed25519, подпись, общий секрет X25519 из ключей Ed25519.
//! - [`kem`] — ML-KEM-768: ключ участника, подпись связки, комбинатор секретов.
//! - [`message_encryption`] — шифрование данных и заголовков (`MessageEncryption`).
//! - [`blockchain`] — цепочка блоков участников, правила проверки, форматы TL.
//! - [`call`] — звонок участника: общий ключ эпохи, шифрование пакетов, проверка из эмодзи.
//! - [`server`] — проверка и порядок блоков и рассылок на сервере.
//!
//! Ядро без ввода-вывода и глобального состояния: время ([`Timestamp`]) и случайность ([`Rng`])
//! передаёт вызывающий.

#![forbid(unsafe_code)]

mod bip39;
mod bitstring;
pub mod blockchain;
pub mod call;
pub mod crypto;
pub mod emoji;
pub mod error;
mod field;
pub mod kem;
pub mod keys;
pub mod message_encryption;
pub mod mnemonic;
pub mod rng;
pub mod server;
pub mod time;
mod tl;
mod trie;

pub use blockchain::{
    Block, Blockchain, Change, ClientBlockchain, GroupBroadcast, GroupParticipant, GroupSharedKey,
    GroupState, POST_QUANTUM_VERSION, ParticipantKem, StateProof, ValidateOptions,
    from_any_to_local, from_local_to_server, from_server_to_local, is_from_server,
};
pub use call::{
    Call, CallEncryption, CallKeyRegistry, CallParticipant, CallState, CallVerification,
    CallVerificationChain, CallVerificationState, CallVerificationWords, VerificationPhase,
};
pub use error::{Error, ErrorCode, Result};
pub use keys::{PrivateKey, PublicKey, Signature};
#[cfg(feature = "getrandom")]
pub use rng::OsRng;
pub use rng::{DeterministicRng, Rng};
pub use server::{BlockInfo, ServerBlockchain};
pub use time::Timestamp;
pub use zeroize::Zeroizing;
