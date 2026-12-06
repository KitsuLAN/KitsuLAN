// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): разбор блока и применение его сервером, клиентом и звонком.
#![no_main]

mod common;

use kitsulan_e2e::{Block, Call, ClientBlockchain, DeterministicRng, from_local_to_server};
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let fx = common::fixture();
    if let Ok(block) = Block::from_tl_serialized(data) {
        let _ = block.to_tl_serialized();
        let _ = block.calc_hash();
    }
    let _ = ClientBlockchain::create_from_block(data);
    // Следующий блок после нулевого — сервером (полная проверка) и клиентом.
    let _ = fx.server.clone().try_apply_block(data);
    if let Ok(mut client) = ClientBlockchain::create_from_block(&fx.zero_block) {
        let _ = client.try_apply_block(data);
    }
    // Звонок с этого блока и звонок, который получает его следующим.
    let mut rng = DeterministicRng::new(data);
    if let Ok(server_block) = from_local_to_server(data.to_vec()) {
        let _ = Call::create(3, fx.keys[2].clone(), &server_block, &mut rng, common::NOW);
        if let Ok(mut call) = Call::create(
            3,
            fx.keys[2].clone(),
            &fx.zero_block_server,
            &mut rng,
            common::NOW,
        ) {
            let _ = call.apply_block(&server_block, &mut rng, common::NOW);
        }
        // То же поверх постквантового нулевого блока (Р366).
        let _ = fx.pq_server.clone().try_apply_block(data);
        if let Ok(mut call) = Call::create(
            3,
            fx.keys[2].clone(),
            &fx.pq_zero_block_server,
            &mut rng,
            common::NOW,
        ) {
            let _ = call.apply_block(&server_block, &mut rng, common::NOW);
        }
    }
});
