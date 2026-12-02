// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): заменяет `td::Timestamp`, которым tde2e читает часы сам.

/// Момент монотонных часов в миллисекундах. Ядро часы не читает: время передаёт вызывающий.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Timestamp(u64);

impl Timestamp {
    pub const fn from_millis(millis: u64) -> Timestamp {
        Timestamp(millis)
    }

    pub const fn as_millis(self) -> u64 {
        self.0
    }

    /// `td::Timestamp::in(delay)`.
    pub(crate) const fn after_millis(self, delay: u64) -> Timestamp {
        Timestamp(self.0.saturating_add(delay))
    }

    /// `td::Timestamp::is_in_past(now)`: момент наступил, если он не позже `now`.
    pub(crate) fn is_in_past(self, now: Timestamp) -> bool {
        self.0 <= now.0
    }
}
