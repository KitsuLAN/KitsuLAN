// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/e2e_errors.h, функции Error() из td/e2e/utils.h.

use core::fmt;

/// Коды ошибок tde2e — те же числа и строки, что в `e2e_errors.h`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(i32)]
pub enum ErrorCode {
    UnknownError = 100,
    Any = 101,
    InvalidInput = 102,
    InvalidKeyId = 103,
    InvalidId = 104,
    InvalidBlock = 200,
    InvalidBlockNoChanges = 201,
    InvalidBlockInvalidSignature = 202,
    InvalidBlockHashMismatch = 203,
    InvalidBlockHeightMismatch = 204,
    InvalidBlockInvalidStateProofGroup = 205,
    InvalidBlockInvalidStateProofSecret = 206,
    InvalidBlockNoPermissions = 207,
    InvalidBlockInvalidGroupState = 208,
    InvalidBlockInvalidSharedSecret = 209,
    InvalidCallGroupStateNotParticipant = 300,
    InvalidCallGroupStateWrongUserId = 301,
    DecryptUnknownEpoch = 400,
    EncryptUnknownEpoch = 401,
    InvalidBroadcastInFuture = 500,
    InvalidBroadcastNotInCommit = 501,
    InvalidBroadcastNotInReveal = 502,
    InvalidBroadcastUnknownUserId = 503,
    InvalidBroadcastAlreadyApplied = 504,
    InvalidBroadcastInvalidReveal = 505,
    InvalidBroadcastInvalidBlockHash = 506,
    InvalidCallChannelId = 600,
    CallFailed = 601,
    CallKeyAlreadyUsed = 602,
}

impl ErrorCode {
    /// Число кода, как в C++ (`static_cast<int>(ErrorCode)`).
    pub const fn code(self) -> i32 {
        self as i32
    }

    /// Строка кода — `tde2e_api::error_string`.
    pub const fn as_str(self) -> &'static str {
        match self {
            ErrorCode::Any => "",
            ErrorCode::UnknownError => "UNKNOWN_ERROR",
            ErrorCode::InvalidInput => "INVALID_INPUT",
            ErrorCode::InvalidKeyId => "INVALID_KEY_ID",
            ErrorCode::InvalidId => "INVALID_ID",
            ErrorCode::InvalidBlock => "INVALID_BLOCK",
            ErrorCode::InvalidBlockNoChanges => "INVALID_BLOCK__NO_CHANGES",
            ErrorCode::InvalidBlockInvalidSignature => "INVALID_BLOCK__INVALID_SIGNATURE",
            ErrorCode::InvalidBlockHashMismatch => "INVALID_BLOCK__HASH_MISMATCH",
            ErrorCode::InvalidBlockHeightMismatch => "INVALID_BLOCK__HEIGHT_MISMATCH",
            ErrorCode::InvalidBlockInvalidStateProofGroup => {
                "INVALID_BLOCK__INVALID_STATE_PROOF__GROUP"
            }
            ErrorCode::InvalidBlockInvalidStateProofSecret => {
                "INVALID_BLOCK__INVALID_STATE_PROOF__SECRET"
            }
            ErrorCode::InvalidBlockInvalidGroupState => "INVALID_BLOCK__INVALID_GROUP_STATE",
            ErrorCode::InvalidBlockInvalidSharedSecret => "INVALID_BLOCK__INVALID_SHARED_SECRET",
            ErrorCode::InvalidBlockNoPermissions => "INVALID_BLOCK__NO_PERMISSIONS",
            ErrorCode::InvalidCallGroupStateNotParticipant => {
                "INVALID_CALL_GROUP_STATE__NOT_PARTICIPANT"
            }
            ErrorCode::InvalidCallGroupStateWrongUserId => {
                "INVALID_CALL_GROUP_STATE__WRONG_USER_ID"
            }
            ErrorCode::DecryptUnknownEpoch => "DECRYPT__UNKNOWN_EPOCH",
            ErrorCode::EncryptUnknownEpoch => "ENCRYPT__UNKNOWN_EPOCH",
            ErrorCode::InvalidBroadcastInFuture => "INVALID_BROADCAST__IN_FUTURE",
            ErrorCode::InvalidBroadcastNotInCommit => "INVALID_BROADCAST__NOT_IN_COMMIT",
            ErrorCode::InvalidBroadcastNotInReveal => "INVALID_BROADCAST__NOT_IN_REVEAL",
            ErrorCode::InvalidBroadcastUnknownUserId => "INVALID_BROADCAST__UNKNOWN_USER_ID",
            ErrorCode::InvalidBroadcastAlreadyApplied => "INVALID_BROADCAST__ALREADY_APPLIED",
            ErrorCode::InvalidBroadcastInvalidReveal => "INVALID_BROADCAST__INVALID_REVEAL",
            ErrorCode::InvalidBroadcastInvalidBlockHash => "INVALID_BROADCAST__INVALID_BLOCK_HASH",
            ErrorCode::CallFailed => "CALL_FAILED",
            ErrorCode::CallKeyAlreadyUsed => "CALL_KEY_ALREADY_USED",
            ErrorCode::InvalidCallChannelId => "INVALID_CALL_CHANNEL_ID",
        }
    }

    /// Код по числу; неизвестное число — `UnknownError`, как `tde2e_api::to_error`.
    pub const fn from_code(code: i32) -> ErrorCode {
        match code {
            101 => ErrorCode::Any,
            102 => ErrorCode::InvalidInput,
            103 => ErrorCode::InvalidKeyId,
            104 => ErrorCode::InvalidId,
            200 => ErrorCode::InvalidBlock,
            201 => ErrorCode::InvalidBlockNoChanges,
            202 => ErrorCode::InvalidBlockInvalidSignature,
            203 => ErrorCode::InvalidBlockHashMismatch,
            204 => ErrorCode::InvalidBlockHeightMismatch,
            205 => ErrorCode::InvalidBlockInvalidStateProofGroup,
            206 => ErrorCode::InvalidBlockInvalidStateProofSecret,
            207 => ErrorCode::InvalidBlockNoPermissions,
            208 => ErrorCode::InvalidBlockInvalidGroupState,
            209 => ErrorCode::InvalidBlockInvalidSharedSecret,
            300 => ErrorCode::InvalidCallGroupStateNotParticipant,
            301 => ErrorCode::InvalidCallGroupStateWrongUserId,
            400 => ErrorCode::DecryptUnknownEpoch,
            401 => ErrorCode::EncryptUnknownEpoch,
            500 => ErrorCode::InvalidBroadcastInFuture,
            501 => ErrorCode::InvalidBroadcastNotInCommit,
            502 => ErrorCode::InvalidBroadcastNotInReveal,
            503 => ErrorCode::InvalidBroadcastUnknownUserId,
            504 => ErrorCode::InvalidBroadcastAlreadyApplied,
            505 => ErrorCode::InvalidBroadcastInvalidReveal,
            506 => ErrorCode::InvalidBroadcastInvalidBlockHash,
            600 => ErrorCode::InvalidCallChannelId,
            601 => ErrorCode::CallFailed,
            602 => ErrorCode::CallKeyAlreadyUsed,
            _ => ErrorCode::UnknownError,
        }
    }
}

impl fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Ошибка: код и текст. Текст собран как в tde2e: `"КОД: подробности"` для ошибок с кодом,
/// просто подробности — для безымянных `td::Status::Error` (у них код `UnknownError`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Error {
    code: ErrorCode,
    message: String,
}

impl Error {
    /// `Error(E)` из utils.h: текст — строка кода.
    pub(crate) fn code_only(code: ErrorCode) -> Error {
        Error {
            code,
            message: code.as_str().to_owned(),
        }
    }

    /// `Error(E, message)` из utils.h.
    pub(crate) fn with(code: ErrorCode, detail: impl AsRef<str>) -> Error {
        Error {
            code,
            message: format!("{}: {}", code.as_str(), detail.as_ref()),
        }
    }

    /// `td::Status::Error("...")` без кода: наружу tde2e отдаёт её как `UnknownError`.
    pub(crate) fn plain(detail: impl Into<String>) -> Error {
        Error {
            code: ErrorCode::UnknownError,
            message: detail.into(),
        }
    }

    pub fn code(&self) -> ErrorCode {
        self.code
    }

    pub fn message(&self) -> &str {
        &self.message
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "[{}] {}", self.code.code(), self.message)
    }
}

impl std::error::Error for Error {}

pub type Result<T> = core::result::Result<T, Error>;
