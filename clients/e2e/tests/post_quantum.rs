// SPDX-License-Identifier: AGPL-3.0-or-later
//! Постквантовая раздача ключа звонка (Р366): участники с ключами ML-KEM-768, гибридный секрет
//! заголовка, правила состава (не смешивать, не откатывать, не подменять ключ ML-KEM) и размер
//! блока. Векторов tdlib тут нет — формат свой; свои векторы — в `vectors`.

use std::sync::Arc;

use kitsulan_e2e::crypto::sha256;
use kitsulan_e2e::kem;
use kitsulan_e2e::{
    Block, Call, Change, ClientBlockchain, DeterministicRng, ErrorCode, GroupParticipant,
    GroupSharedKey, GroupState, POST_QUANTUM_VERSION, PrivateKey, ServerBlockchain, Timestamp,
    from_local_to_server, from_server_to_local,
};

const PERMISSIONS: i32 = 3;

fn pq(user_id: i64, key: &PrivateKey) -> GroupParticipant {
    GroupParticipant::post_quantum(user_id, PERMISSIONS, key)
}

fn group(participants: Vec<GroupParticipant>) -> Arc<GroupState> {
    Arc::new(GroupState {
        participants,
        external_permissions: PERMISSIONS,
    })
}

fn keys(rng: &mut DeterministicRng, count: usize) -> Vec<PrivateKey> {
    (0..count).map(|_| PrivateKey::generate(rng)).collect()
}

fn shared_key_of(block: &Block) -> &GroupSharedKey {
    block
        .changes
        .iter()
        .find_map(|change| match change {
            Change::SetSharedKey(key) => Some(&**key),
            _ => None,
        })
        .expect("блок с общим ключом")
}

/// Блок с заменённым составом, заново подписанный `signer` (как его прислал бы злоумышленник с
/// правами).
fn resign_with_group(block: &[u8], group_state: Arc<GroupState>, signer: &PrivateKey) -> Vec<u8> {
    let mut block = Block::from_tl_serialized(block).unwrap();
    for change in &mut block.changes {
        if let Change::SetGroupState(state) = change {
            *state = group_state.clone();
        }
    }
    block.sign_inplace(signer).unwrap();
    block.to_tl_serialized().unwrap()
}

struct Joined {
    server: ServerBlockchain,
    keys: Vec<PrivateKey>,
    calls: Vec<Call>,
}

/// Звонок: первый — нулевым блоком, остальные — «вхожу сам», через журнал сервера.
fn join_all(seed: &[u8], count: usize) -> Joined {
    let mut rng = DeterministicRng::new(seed);
    let now = Timestamp::from_millis(1_000_000);
    let keys = keys(&mut rng, count);
    let mut server = ServerBlockchain::with_history(32);
    let zero = Call::create_zero_block(&keys[0], group(vec![pq(10, &keys[0])]), &mut rng).unwrap();
    server.try_apply_block(&zero).unwrap();
    let mut last = server.get_block(0, 0).unwrap();
    let mut calls = vec![Call::create(10, keys[0].clone(), &last, &mut rng, now).unwrap()];
    for (i, key) in keys.iter().enumerate().skip(1) {
        let user_id = 10 + i as i64;
        let block = Call::create_self_add_block(key, &last, &pq(user_id, key), &mut rng).unwrap();
        let info = server.try_apply_block(&block).unwrap();
        last = server.get_block(info.height as usize, 0).unwrap();
        for call in &mut calls {
            call.apply_block(&last, &mut rng, now).unwrap();
        }
        calls.push(Call::create(user_id, key.clone(), &last, &mut rng, now).unwrap());
    }
    Joined {
        server,
        keys,
        calls,
    }
}

#[test]
fn post_quantum_call_end_to_end() {
    let Joined {
        mut server,
        keys,
        mut calls,
    } = join_all(b"pq-call", 4);
    let mut rng = DeterministicRng::new(b"pq-call-2");
    let now = Timestamp::from_millis(1_000_000);

    let state = calls[0].get_group_state().unwrap();
    assert!(state.is_post_quantum());
    assert_eq!(state.version(), POST_QUANTUM_VERSION);
    let key = calls[0].shared_key().unwrap();
    for call in &calls {
        assert_eq!(call.shared_key().unwrap(), key);
    }

    // В блоке — шифртекст ML-KEM каждому участнику, в порядке получателей.
    let height = server.get_height().height as usize;
    let last = from_server_to_local(server.get_block(height, 0).unwrap()).unwrap();
    let shared = shared_key_of(&Block::from_tl_serialized(&last).unwrap()).clone();
    assert_eq!(shared.dest_user_id, vec![10, 11, 12, 13]);
    assert_eq!(shared.dest_kem_ciphertext.len(), 4);
    assert!(
        shared
            .dest_kem_ciphertext
            .iter()
            .all(|c| c.len() == kem::CIPHERTEXT_BYTES)
    );

    // Пакеты ходят по новому ключу.
    let packet = calls[0].encrypt(1, b"pq hello", 0, &mut rng, now).unwrap();
    assert_eq!(calls[3].decrypt(10, 1, &packet, now).unwrap(), b"pq hello");

    // Уборка: состав без 13, ключ новый; убранный в новую эпоху не попадает.
    let remaining: Vec<GroupParticipant> = state
        .participants
        .iter()
        .filter(|p| p.user_id != 13)
        .cloned()
        .collect();
    let remove = calls[1]
        .build_change_state(group(remaining), &mut rng)
        .unwrap();
    let info = server.try_apply_block(&remove).unwrap();
    assert_eq!(info.signer, keys[1].public_key());
    let last = server.get_block(info.height as usize, 0).unwrap();
    for call in &mut calls[..3] {
        call.apply_block(&last, &mut rng, now).unwrap();
    }
    let new_key = calls[0].shared_key().unwrap();
    assert_ne!(new_key, key);
    for call in &calls[..3] {
        assert_eq!(call.shared_key().unwrap(), new_key);
    }
    assert_eq!(
        calls[3]
            .apply_block(&last, &mut rng, now)
            .unwrap_err()
            .code(),
        ErrorCode::CallFailed
    );
}

#[test]
fn kem_half_is_load_bearing() {
    // Испорченный шифртекст ML-KEM одного участника (подпись блока заново — сервер шифр не видит):
    // остальные ключ получают, он — нет. Значит, секрет заголовка и правда зависит от ML-KEM.
    let Joined {
        mut server,
        keys,
        mut calls,
    } = join_all(b"pq-tamper", 3);
    let mut rng = DeterministicRng::new(b"pq-tamper-2");
    let now = Timestamp::from_millis(1_000_000);

    let state = calls[0].get_group_state().unwrap();
    let block = calls[0]
        .build_change_state(state.clone(), &mut rng)
        .unwrap();
    let mut block = Block::from_tl_serialized(&block).unwrap();
    for change in &mut block.changes {
        if let Change::SetSharedKey(key) = change {
            let mut key = (**key).clone();
            let victim = key.dest_user_id.iter().position(|id| *id == 12).unwrap();
            key.dest_kem_ciphertext[victim][100] ^= 1;
            *change = Change::SetSharedKey(Arc::new(key));
        }
    }
    block.sign_inplace(&keys[0]).unwrap();
    let info = server
        .try_apply_block(&block.to_tl_serialized().unwrap())
        .unwrap();
    let last = server.get_block(info.height as usize, 0).unwrap();
    calls[0].apply_block(&last, &mut rng, now).unwrap();
    calls[1].apply_block(&last, &mut rng, now).unwrap();
    assert_eq!(
        calls[0].shared_key().unwrap(),
        calls[1].shared_key().unwrap()
    );
    assert!(calls[2].apply_block(&last, &mut rng, now).is_err());
}

#[test]
fn group_rules() {
    let mut rng = DeterministicRng::new(b"pq-rules");
    let keys = keys(&mut rng, 3);
    let invalid_group = |result: kitsulan_e2e::Result<Vec<u8>>| {
        assert_eq!(
            result.unwrap_err().code(),
            ErrorCode::InvalidBlockInvalidGroupState
        );
    };

    // Смешанная группа.
    let classical = GroupParticipant::new(11, PERMISSIONS, keys[1].public_key());
    invalid_group(Call::create_zero_block(
        &keys[0],
        group(vec![pq(10, &keys[0]), classical.clone()]),
        &mut rng,
    ));

    // Версия 2 без ключа ML-KEM; ключ ML-KEM у версии 1; ключ не того размера.
    let mut no_kem = pq(10, &keys[0]);
    no_kem.kem = None;
    invalid_group(Call::create_zero_block(
        &keys[0],
        group(vec![no_kem]),
        &mut rng,
    ));
    let mut old_version = pq(10, &keys[0]);
    old_version.version = 1;
    invalid_group(Call::create_zero_block(
        &keys[0],
        group(vec![old_version]),
        &mut rng,
    ));
    let mut short = pq(10, &keys[0]);
    short.kem.as_mut().unwrap().public_key.pop();
    invalid_group(Call::create_zero_block(
        &keys[0],
        group(vec![short]),
        &mut rng,
    ));

    // Чужой ключ ML-KEM (с чужой подписью связки) за участника: ни собрать, ни подписанным
    // блоком провести через сервер или клиента.
    let honest = group(vec![pq(10, &keys[0]), pq(11, &keys[1])]);
    let mut forged = (*honest).clone();
    forged.participants[1].kem = forged.participants[0].kem.clone();
    let forged = Arc::new(forged);
    invalid_group(Call::create_zero_block(&keys[0], forged.clone(), &mut rng));
    let zero = Call::create_zero_block(&keys[0], honest, &mut rng).unwrap();
    let bad = resign_with_group(&zero, forged, &keys[0]);
    assert_eq!(
        ServerBlockchain::new()
            .check_block(&bad)
            .unwrap_err()
            .code(),
        ErrorCode::InvalidBlockInvalidGroupState
    );
    assert_eq!(
        ClientBlockchain::create_from_block(&bad)
            .unwrap_err()
            .code(),
        ErrorCode::InvalidBlockInvalidGroupState
    );

    // Откат к классике участником с правами: состав тот же, но без ключей ML-KEM.
    let Joined {
        mut server,
        keys,
        calls,
    } = join_all(b"pq-downgrade", 2);
    let state = calls[0].get_group_state().unwrap();
    let downgraded = group(
        state
            .participants
            .iter()
            .map(|p| GroupParticipant::new(p.user_id, p.flags, p.public_key))
            .collect(),
    );
    let honest_block = calls[0].build_change_state(state, &mut rng).unwrap();
    let bad = resign_with_group(&honest_block, downgraded, &keys[0]);
    assert_eq!(
        server.try_apply_block(&bad).unwrap_err().code(),
        ErrorCode::InvalidBlockInvalidGroupState
    );
}

#[test]
fn shared_key_rules() {
    let mut rng = DeterministicRng::new(b"pq-shared");
    let keys = keys(&mut rng, 2);
    let zero = Call::create_zero_block(
        &keys[0],
        group(vec![pq(10, &keys[0]), pq(11, &keys[1])]),
        &mut rng,
    )
    .unwrap();
    let with_shared_key = |edit: &dyn Fn(&mut GroupSharedKey)| {
        let mut block = Block::from_tl_serialized(&zero).unwrap();
        for change in &mut block.changes {
            if let Change::SetSharedKey(key) = change {
                let mut key = (**key).clone();
                edit(&mut key);
                *change = Change::SetSharedKey(Arc::new(key));
            }
        }
        block.sign_inplace(&keys[0]).unwrap();
        block.to_tl_serialized().unwrap()
    };
    ServerBlockchain::new().check_block(&zero).unwrap();
    for bad in [
        // Без шифртекстов ML-KEM (классический общий ключ) в постквантовой группе.
        with_shared_key(&|key| key.dest_kem_ciphertext.clear()),
        // Не всем.
        with_shared_key(&|key| {
            key.dest_kem_ciphertext.pop();
        }),
        // Не того размера.
        with_shared_key(&|key| {
            key.dest_kem_ciphertext[0].pop();
        }),
    ] {
        assert_eq!(
            ServerBlockchain::new()
                .check_block(&bad)
                .unwrap_err()
                .code(),
            ErrorCode::InvalidBlockInvalidSharedSecret
        );
    }

    // Шифртексты ML-KEM в классической группе.
    let classical = Call::create_zero_block(
        &keys[0],
        group(vec![GroupParticipant::new(
            10,
            PERMISSIONS,
            keys[0].public_key(),
        )]),
        &mut rng,
    )
    .unwrap();
    let mut block = Block::from_tl_serialized(&classical).unwrap();
    for change in &mut block.changes {
        if let Change::SetSharedKey(key) = change {
            let mut key = (**key).clone();
            key.dest_kem_ciphertext = vec![vec![0; kem::CIPHERTEXT_BYTES]];
            *change = Change::SetSharedKey(Arc::new(key));
        }
    }
    block.sign_inplace(&keys[0]).unwrap();
    assert_eq!(
        ServerBlockchain::new()
            .check_block(&block.to_tl_serialized().unwrap())
            .unwrap_err()
            .code(),
        ErrorCode::InvalidBlockInvalidSharedSecret
    );
}

#[test]
fn serialization_roundtrip_and_constructors() {
    let mut rng = DeterministicRng::new(b"pq-tl");
    let keys = keys(&mut rng, 2);
    let zero = Call::create_zero_block(
        &keys[0],
        group(vec![pq(10, &keys[0]), pq(11, &keys[1])]),
        &mut rng,
    )
    .unwrap();
    let block = Block::from_tl_serialized(&zero).unwrap();
    assert_eq!(block.to_tl_serialized().unwrap(), zero);
    let contains = |id: i32| zero.windows(4).any(|w| w == id.to_le_bytes());
    assert!(contains(
        kitsulan_e2e::blockchain::tl_id::GROUP_PARTICIPANT_PQ
    ));
    assert!(contains(kitsulan_e2e::blockchain::tl_id::SHARED_KEY_PQ));
    assert!(!contains(
        kitsulan_e2e::blockchain::tl_id::GROUP_PARTICIPANT
    ));
    // Через сервер и обратно — тот же блок.
    let server = from_local_to_server(zero.clone()).unwrap();
    assert_eq!(from_server_to_local(server).unwrap(), zero);
}

#[test]
fn block_size() {
    // Р366: участник с ключом ML-KEM и шифртекстом — около 2,4 КБ блока. Предел блока у ядра —
    // 512 КиБ (`Kitsulan.Voice.E2E`): 200 участников в него входят.
    let mut rng = DeterministicRng::new(b"pq-size");
    let keys = keys(&mut rng, 200);
    let size = |count: usize, rng: &mut DeterministicRng| {
        let participants = keys[..count]
            .iter()
            .enumerate()
            .map(|(i, key)| pq(i as i64 + 1, key))
            .collect();
        Call::create_zero_block(&keys[0], group(participants), rng)
            .unwrap()
            .len()
    };
    let one = size(1, &mut rng);
    let hundred = size(100, &mut rng);
    let two_hundred = size(200, &mut rng);
    let per_participant = (two_hundred - hundred) / 100;
    assert!(
        (2_300..2_500).contains(&per_participant),
        "{per_participant}"
    );
    assert!(hundred < 250 * 1024, "{hundred}");
    assert!(two_hundred < 512 * 1024, "{two_hundred}");
    assert!(one < 4 * 1024, "{one}");
}

#[test]
fn vectors() {
    // Свои векторы формата и вывода ключей: изменился любой байт — тест падает.
    let mut rng = DeterministicRng::new(b"kitsulan-pq-vector");
    let key = PrivateKey::generate(&mut rng);
    let kem_public_key = kem::public_key(&key);
    let zero = Call::create_zero_block(&key, group(vec![pq(42, &key)]), &mut rng).unwrap();
    let combined = kem::combine(
        &[1; 32],
        &[2; 32],
        &kitsulan_e2e::PublicKey::from_bytes([3; 32]),
        &kitsulan_e2e::PublicKey::from_bytes([4; 32]),
    );
    let hex = |bytes: &[u8]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
    assert_eq!(hex(&sha256(&kem_public_key)), KEM_PUBLIC_KEY_SHA256);
    assert_eq!(hex(&combined[..]), COMBINED);
    assert_eq!(hex(&sha256(&zero)), ZERO_BLOCK_SHA256);
    assert_eq!(zero.len(), ZERO_BLOCK_LEN);

    // Блок вектора открывается: ключ участника из того же зерна.
    let server = from_local_to_server(zero).unwrap();
    let call = Call::create(
        42,
        key.clone(),
        &server,
        &mut rng,
        Timestamp::from_millis(0),
    )
    .unwrap();
    assert_eq!(hex(&sha256(&call.shared_key().unwrap())), SHARED_KEY_SHA256);

    // Перекрёстная проверка с OpenSSL 3.6: тот же ключ ML-KEM он выводит из того же зерна
    // (`openssl genpkey -algorithm ML-KEM-768 -pkeyopt hexseed:…`, SHA-256 ключа — выше), а его
    // инкапсуляцию к этому ключу наша декапсуляция открывает тем же секретом.
    let fixture = include_str!("fixtures/pq_openssl.txt");
    let field = |name: &str| -> Vec<u8> {
        let line = fixture
            .lines()
            .find_map(|line| line.strip_prefix(name)?.strip_prefix(' '))
            .unwrap();
        (0..line.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&line[i..i + 2], 16).unwrap())
            .collect()
    };
    let secret = kem::decapsulate(&key, &field("ciphertext")).unwrap();
    assert_eq!(secret.to_vec(), field("secret"));
}

const KEM_PUBLIC_KEY_SHA256: &str =
    "00120a28261c90f9ef112064d5d3c822e56565a2be21478c684d141fc460318a";
// Совпадает с `hashlib.sha3_256` Python от тех же байт.
const COMBINED: &str = "6ce7927677de1156287dcc8db46f3128852d5a80e1ead0159482e688c42916f6";
const ZERO_BLOCK_SHA256: &str = "cfcc2ee60747899ed4943d43d96759b924365660baac47a9776a640a0fa14a61";
const ZERO_BLOCK_LEN: usize = 2760;
const SHARED_KEY_SHA256: &str = "3457070e3313fbeb028caac50b5deb1ae8377e3aa556eb51c82f45845c09ad8d";
