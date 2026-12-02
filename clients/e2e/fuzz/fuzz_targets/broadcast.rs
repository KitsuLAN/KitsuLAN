// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): рассылки проверки — разбор, цепочка сервера, участник.
#![no_main]

mod common;

use kitsulan_e2e::{GroupBroadcast, from_local_to_server};
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let fx = common::fixture();
    if let Ok(broadcast) = GroupBroadcast::from_bytes(data) {
        let _ = broadcast.to_bytes();
    }
    let _ = fx.server.clone().try_apply_broadcast(data);
    if let Ok(server_message) = from_local_to_server(data.to_vec()) {
        let mut receiver = fx.receiver.lock().unwrap();
        let _ = receiver.receive_inbound_message(&server_message);
    }
});
