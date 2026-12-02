// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): общий для целей фаззинга звонок из трёх участников, собранный детерминированно.

#![allow(dead_code)]

use std::sync::{Arc, Mutex, OnceLock};

use kitsulan_e2e::{
    Call, CallParticipant, CallState, DeterministicRng, PrivateKey, ServerBlockchain, Timestamp,
    from_local_to_server,
};

pub const NOW: Timestamp = Timestamp::from_millis(0);

pub struct Fixture {
    pub keys: Vec<PrivateKey>,
    /// Нулевой блок, локальный и серверный формат.
    pub zero_block: Vec<u8>,
    pub zero_block_server: Vec<u8>,
    /// Сервер, принявший нулевой блок.
    pub server: ServerBlockchain,
    /// Участник 2: принимает рассылки и пакеты от участника 1.
    pub receiver: Mutex<Call>,
}

pub fn fixture() -> &'static Fixture {
    static FIXTURE: OnceLock<Fixture> = OnceLock::new();
    FIXTURE.get_or_init(|| {
        let mut rng = DeterministicRng::new(b"kitsulan-e2e-fuzz");
        let keys: Vec<PrivateKey> = (0..3).map(|_| PrivateKey::generate(&mut rng)).collect();
        let state = CallState {
            height: 0,
            participants: keys
                .iter()
                .enumerate()
                .map(|(i, key)| CallParticipant {
                    user_id: i as i64 + 1,
                    public_key: key.public_key(),
                    permissions: 3,
                })
                .collect(),
        };
        let zero_block =
            Call::create_zero_block(&keys[0], Arc::new(state.to_group_state()), &mut rng).unwrap();
        let zero_block_server = from_local_to_server(zero_block.clone()).unwrap();
        let mut server = ServerBlockchain::new();
        server.try_apply_block(&zero_block).unwrap();
        let receiver = Call::create(2, keys[1].clone(), &zero_block_server, &mut rng, NOW).unwrap();
        Fixture {
            keys,
            zero_block,
            zero_block_server,
            server,
            receiver: Mutex::new(receiver),
        }
    })
}
