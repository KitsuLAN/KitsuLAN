// SPDX-License-Identifier: AGPL-3.0-or-later
//! Серверная цепочка KitsuLAN (Ш7д): проверка без записи, сведения о блоке, предел истории и
//! рассылки по участнику — то, на чём ядро строит свои правила.

use std::sync::Arc;

use kitsulan_e2e::{
    Call, CallParticipant, CallState, DeterministicRng, ErrorCode, GroupParticipant, GroupState,
    PrivateKey, ServerBlockchain, Timestamp,
};

fn self_participant(user_id: i64, key: &PrivateKey) -> GroupParticipant {
    CallParticipant {
        user_id,
        public_key: key.public_key(),
        permissions: 3,
    }
    .to_self_participant()
}

#[test]
fn check_info_history_and_broadcasts() {
    let mut rng = DeterministicRng::new(b"server-history");
    let now = Timestamp::from_millis(1_000_000);
    let keys: Vec<PrivateKey> = (0..4).map(|_| PrivateKey::generate(&mut rng)).collect();
    let mut server = ServerBlockchain::with_history(2);

    let state = CallState {
        height: 0,
        participants: vec![CallParticipant {
            user_id: 10,
            public_key: keys[0].public_key(),
            permissions: 3,
        }],
    };
    let zero =
        Call::create_zero_block(&keys[0], Arc::new(state.to_group_state()), &mut rng).unwrap();

    // Проверка не меняет цепочку и говорит, кто подписал и какой состав будет.
    let info = server.check_block(&zero).unwrap();
    assert_eq!(server.get_height().height, -1);
    assert_eq!(info.height, 0);
    assert_eq!(info.signer, keys[0].public_key());
    assert_eq!(info.group_state.participants.len(), 1);
    server.try_apply_block(&zero).unwrap();
    let zero_server = server.get_block(0, 0).unwrap();

    // Вход поверх устаревшего блока — несовпадение хеша или высоты.
    let mut last = zero_server.clone();
    let mut calls = vec![Call::create(10, keys[0].clone(), &last, &mut rng, now).unwrap()];
    for (i, key) in keys.iter().enumerate().skip(1) {
        let user_id = 10 + i as i64;
        let block =
            Call::create_self_add_block(key, &last, &self_participant(user_id, key), &mut rng)
                .unwrap();
        let info = server.try_apply_block(&block).unwrap();
        assert_eq!(info.signer, key.public_key());
        assert_eq!(info.group_state.participants.len(), i + 1);
        last = server.get_block(info.height as usize, 0).unwrap();
        for call in &mut calls {
            call.apply_block(&last, &mut rng, now).unwrap();
        }
        calls.push(Call::create(user_id, key.clone(), &last, &mut rng, now).unwrap());
    }
    let stale = Call::create_self_add_block(
        &keys[1],
        &zero_server,
        &self_participant(11, &keys[1]),
        &mut rng,
    )
    .unwrap();
    assert_eq!(
        server.check_block(&stale).unwrap_err().code(),
        ErrorCode::InvalidBlockHeightMismatch
    );

    // Держатся два последних блока.
    assert_eq!(server.get_height().height, 3);
    assert!(server.get_block(1, 0).is_err());
    let (first, blocks) = server.blocks_from(0);
    assert_eq!((first, blocks.len()), (2, 2));
    assert_eq!(blocks[1], last);

    // Рассылки: от чужого имени — нет; своя — да; после нового блока прошлые не хранятся и не
    // принимаются в раздачу.
    let commits: Vec<Vec<u8>> = calls
        .iter_mut()
        .flat_map(|call| call.pull_outbound_messages().unwrap())
        .collect();
    assert_eq!(commits.len(), 4);
    assert!(server.try_apply_broadcast_from(11, &commits[0]).is_err());
    assert!(server.try_apply_broadcast_from(10, &commits[0]).unwrap());
    assert_eq!(server.next_broadcast(), 1);

    let state = GroupState {
        participants: calls[0]
            .get_group_state()
            .unwrap()
            .participants
            .iter()
            .filter(|p| p.user_id != 13)
            .cloned()
            .collect(),
        external_permissions: 3,
    };
    let remove = calls[0]
        .build_change_state(Arc::new(state), &mut rng)
        .unwrap();
    let info = server.try_apply_block(&remove).unwrap();
    assert_eq!(info.signer, keys[0].public_key());
    assert_eq!(info.group_state.participants.len(), 3);
    assert_eq!(server.broadcasts_from(0), (1, vec![]));
    assert!(!server.try_apply_broadcast_from(11, &commits[1]).unwrap());
    assert_eq!(server.next_broadcast(), 1);
}
