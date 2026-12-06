// SPDX-License-Identifier: AGPL-3.0-or-later
// Часть переноса tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License
// 1.0): детерминированная «тряска» входов от сети — блоков, рассылок и пакетов. Ничто не должно
// паниковать; то же, что цели фаззинга в fuzz/, но без libFuzzer. Блоки — и классические, и
// постквантовые (Р366): с ключами ML-KEM и их шифртекстами.

use std::sync::Arc;

use kitsulan_e2e::{
    Block, Call, CallParticipant, CallState, CallVerificationChain, ClientBlockchain,
    DeterministicRng, GroupBroadcast, GroupParticipant, GroupState, PrivateKey, Rng,
    ServerBlockchain, Timestamp, from_local_to_server, from_server_to_local,
};

fn next_u32(rng: &mut DeterministicRng) -> u32 {
    let mut buf = [0u8; 4];
    rng.fill_bytes(&mut buf);
    u32::from_le_bytes(buf)
}

/// Случайная порча: переворот битов, обрезка, вставка, замена слова на «большое» число.
fn mutate(rng: &mut DeterministicRng, input: &[u8]) -> Vec<u8> {
    let mut out = input.to_vec();
    let rounds = 1 + next_u32(rng) % 4;
    for _ in 0..rounds {
        if out.is_empty() {
            out.push(next_u32(rng) as u8);
            continue;
        }
        let pos = next_u32(rng) as usize % out.len();
        match next_u32(rng) % 5 {
            0 => out[pos] ^= 1 << (next_u32(rng) % 8),
            1 => out.truncate(pos),
            2 => {
                let mut extra = vec![0u8; (next_u32(rng) % 16) as usize];
                rng.fill_bytes(&mut extra);
                out.splice(pos..pos, extra);
            }
            3 => {
                let aligned = pos & !3;
                if aligned + 4 <= out.len() {
                    let big =
                        [0xffu32, 0x7fff_ffff, 0xffff_ffff, 254, 255][next_u32(rng) as usize % 5];
                    out[aligned..aligned + 4].copy_from_slice(&big.to_le_bytes());
                }
            }
            _ => out[pos] = next_u32(rng) as u8,
        }
    }
    out
}

struct Fixture {
    keys: Vec<PrivateKey>,
    blocks: Vec<Vec<u8>>,
    broadcasts: Vec<Vec<u8>>,
    packets: Vec<Vec<u8>>,
}

fn fixture(rng: &mut DeterministicRng) -> Fixture {
    let now = Timestamp::from_millis(0);
    let keys: Vec<PrivateKey> = (0..3).map(|_| PrivateKey::generate(rng)).collect();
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
    let zero = Call::create_zero_block(&keys[0], Arc::new(state.to_group_state()), rng).unwrap();
    let zero_server = from_local_to_server(zero.clone()).unwrap();
    let mut a = Call::create(1, keys[0].clone(), &zero_server, rng, now).unwrap();
    let mut b = Call::create(2, keys[1].clone(), &zero_server, rng, now).unwrap();
    let next = a.create_change_state_block(&state, rng).unwrap();
    let mut broadcasts = a.pull_outbound_messages().unwrap();
    broadcasts.extend(b.pull_outbound_messages().unwrap());
    let packets = vec![
        a.encrypt(0, b"", 0, rng, now).unwrap(),
        a.encrypt(3, &[7u8; 100], 10, rng, now).unwrap(),
    ];
    b.decrypt(1, 3, &packets[1], now).unwrap();

    // Тот же состав постквантовым: нулевой блок и смена состава.
    let pq_group = Arc::new(GroupState {
        participants: keys
            .iter()
            .enumerate()
            .map(|(i, key)| GroupParticipant::post_quantum(i as i64 + 1, 3, key))
            .collect(),
        external_permissions: 3,
    });
    let pq_zero = Call::create_zero_block(&keys[0], pq_group.clone(), rng).unwrap();
    let pq_call = Call::create(
        1,
        keys[0].clone(),
        &from_local_to_server(pq_zero.clone()).unwrap(),
        rng,
        now,
    )
    .unwrap();
    let pq_next = pq_call.build_change_state(pq_group, rng).unwrap();
    Fixture {
        keys,
        blocks: vec![zero, next, pq_zero, pq_next],
        broadcasts,
        packets,
    }
}

#[test]
fn mutated_inputs_never_panic() {
    let mut rng = DeterministicRng::new(b"robustness");
    let now = Timestamp::from_millis(0);
    let fx = fixture(&mut rng);
    let zero_server = from_local_to_server(fx.blocks[0].clone()).unwrap();

    let mut server = ServerBlockchain::new();
    server.try_apply_block(&fx.blocks[0]).unwrap();
    let mut receiver = Call::create(2, fx.keys[1].clone(), &zero_server, &mut rng, now).unwrap();

    let mut accepted_blocks = 0;
    for iteration in 0..3000 {
        let block = &fx.blocks[iteration % fx.blocks.len()];
        let bad = mutate(&mut rng, block);
        if let Ok(parsed) = Block::from_tl_serialized(&bad) {
            // Разобранное снова сериализуется без паники.
            let _ = parsed.to_tl_serialized();
            let _ = parsed.calc_hash();
        }
        let _ = ClientBlockchain::create_from_block(&bad);
        if server.clone().try_apply_block(&bad).is_ok() {
            accepted_blocks += 1;
        }
        let bad_server = from_local_to_server(bad.clone()).unwrap_or_default();
        let _ = Call::create(3, fx.keys[2].clone(), &bad_server, &mut rng, now);
        let _ = from_server_to_local(bad.clone());

        let broadcast = &fx.broadcasts[iteration % fx.broadcasts.len()];
        let bad = mutate(&mut rng, broadcast);
        let _ = GroupBroadcast::from_bytes(&bad);
        let mut chain = CallVerificationChain::new();
        chain.on_new_main_block(server.get_blockchain()).unwrap();
        let _ = chain.try_apply_block(&bad);
        let _ = server.clone().try_apply_broadcast(&bad);
        let _ = receiver.receive_inbound_message(&from_local_to_server(bad).unwrap_or_default());

        let packet = &fx.packets[iteration % fx.packets.len()];
        let bad = mutate(&mut rng, packet);
        let _ = receiver.decrypt(1, 3, &bad, now);
    }
    // Порча почти всегда ломает подпись; принятыми бывают лишь блоки, где испорчены
    // байты вне подписанного содержимого (например, неиспользуемые биты флагов).
    assert!(accepted_blocks < 3000);
    // Звонок получателя не сломан рассылками и пакетами (блоки ему не подавались).
    assert!(receiver.get_status().is_ok());
}

#[test]
fn random_bytes_never_panic() {
    let mut rng = DeterministicRng::new(b"random-bytes");
    let now = Timestamp::from_millis(0);
    let fx = fixture(&mut rng);
    let zero_server = from_local_to_server(fx.blocks[0].clone()).unwrap();
    let mut receiver = Call::create(2, fx.keys[1].clone(), &zero_server, &mut rng, now).unwrap();
    for _ in 0..2000 {
        let len = (next_u32(&mut rng) % 600) as usize;
        let mut data = vec![0u8; len];
        rng.fill_bytes(&mut data);
        // Начало — настоящий номер конструктора, чтобы разбор шёл дальше заголовка.
        if len >= 4 {
            let ids = [
                0x639a3db6u32,
                0xd1512ae7,
                0x83f4f9d8,
                0x639a3db7,
                0xd1512ae8,
            ];
            let id = ids[next_u32(&mut rng) as usize % ids.len()];
            data[..4].copy_from_slice(&id.to_le_bytes());
        }
        let _ = Block::from_tl_serialized(&data);
        let _ = GroupBroadcast::from_bytes(&data);
        let _ = ServerBlockchain::new().try_apply_block(&data);
        let _ = receiver.receive_inbound_message(&data);
        let _ = receiver.decrypt(1, 0, &data, now);
    }
    assert!(receiver.get_status().is_ok());
}
