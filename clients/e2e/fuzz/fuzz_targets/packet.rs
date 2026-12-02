// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): расшифровка пакета звонка.
#![no_main]

mod common;

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let fx = common::fixture();
    let mut receiver = fx.receiver.lock().unwrap();
    let channel = data.first().map_or(0, |b| *b as i32);
    let _ = receiver.decrypt(1, channel, data, common::NOW);
});
