// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// Call.Basic_API и E2E_Blockchain.Call из tde2e/test/e2e.cpp; CallTester — из
// td/e2e/TestBlockchain.{h,cpp}.

use std::collections::BTreeSet;
use std::sync::Arc;

use kitsulan_e2e::server::Height;
use kitsulan_e2e::{
    Call, CallKeyRegistry, CallParticipant, CallState, DeterministicRng, ErrorCode, PrivateKey,
    ServerBlockchain, Timestamp, from_local_to_server,
};

fn server(bytes: Vec<u8>) -> Vec<u8> {
    from_local_to_server(bytes).unwrap()
}

fn participant(user_id: i64, key: &PrivateKey) -> CallParticipant {
    CallParticipant {
        user_id,
        public_key: key.public_key(),
        permissions: 3,
    }
}

#[test]
fn basic_api() {
    let mut rng = DeterministicRng::new(b"call-basic-api");
    let now = Timestamp::from_millis(1_000_000);
    let keys: Vec<PrivateKey> = (0..4).map(|_| PrivateKey::generate(&mut rng)).collect();
    let (key0, key1, key2, key3) = (&keys[0], &keys[1], &keys[2], &keys[3]);

    let zero_state = CallState {
        height: 0,
        participants: vec![participant(-1, key0)],
    };
    let zero_block = server(
        Call::create_zero_block(key0, Arc::new(zero_state.to_group_state()), &mut rng).unwrap(),
    );

    let mut registry = CallKeyRegistry::default();
    registry.register(&key0.public_key()).unwrap();
    let _call0 = Call::create(-1, key0.clone(), &zero_block, &mut rng, now).unwrap();
    assert_eq!(
        registry.register(&key0.public_key()).unwrap_err().code(),
        ErrorCode::CallKeyAlreadyUsed
    );

    let block0 = server(
        Call::create_self_add_block(
            key1,
            &zero_block,
            &participant(1, key1).to_self_participant(),
            &mut rng,
        )
        .unwrap(),
    );
    let mut call1 = Call::create(1, key1.clone(), &block0, &mut rng, now).unwrap();

    let block1 = server(
        Call::create_self_add_block(
            key2,
            &block0,
            &participant(2, key2).to_self_participant(),
            &mut rng,
        )
        .unwrap(),
    );
    call1.apply_block(&block1, &mut rng, now).unwrap();
    let mut call2 = Call::create(2, key2.clone(), &block1, &mut rng, now).unwrap();
    assert_eq!(
        call2.get_verification_words().unwrap().words,
        call1.get_verification_words().unwrap().words
    );
    assert_eq!(call1.shared_key().unwrap(), call2.shared_key().unwrap());

    let state23 = CallState {
        height: 0,
        participants: vec![participant(2, key2), participant(3, key3)],
    };
    let block2 = server(call2.create_change_state_block(&state23, &mut rng).unwrap());
    let mut call3 = Call::create(3, key3.clone(), &block2, &mut rng, now).unwrap();
    call2.apply_block(&block2, &mut rng, now).unwrap();
    // Участника 1 удалили: его звонок ломается.
    assert!(call1.apply_block(&block2, &mut rng, now).is_err());
    assert_eq!(
        call1.get_height().unwrap_err().code(),
        ErrorCode::CallFailed
    );
    assert_eq!(
        call2.get_verification_words().unwrap().words,
        call3.get_verification_words().unwrap().words
    );
    assert_eq!(call2.get_state().unwrap(), state23);

    let block31 = server(call2.create_change_state_block(&state23, &mut rng).unwrap());
    call2.apply_block(&block31, &mut rng, now).unwrap();
    let commit2 = server(call2.pull_outbound_messages().unwrap().remove(0));
    call2.receive_inbound_message(&commit2).unwrap();
    // У call3 высота ещё прежняя: обязательство откладывается.
    call3.receive_inbound_message(&commit2).unwrap();

    call3.apply_block(&block31, &mut rng, now).unwrap();
    let commit3 = server(call3.pull_outbound_messages().unwrap().remove(0));
    assert_ne!(commit2, commit3);
    call2.receive_inbound_message(&commit3).unwrap();
    call3.receive_inbound_message(&commit3).unwrap();

    let reveal2 = server(call2.pull_outbound_messages().unwrap().remove(0));
    let reveal3 = server(call3.pull_outbound_messages().unwrap().remove(0));
    call2.receive_inbound_message(&reveal2).unwrap();
    call2.receive_inbound_message(&reveal3).unwrap();
    call3.receive_inbound_message(&reveal2).unwrap();
    call3.receive_inbound_message(&reveal3).unwrap();

    let state2 = call2.get_verification_state().unwrap();
    let state3 = call3.get_verification_state().unwrap();
    assert!(state2.emoji_hash.is_some());
    assert_eq!(state2.emoji_hash, state3.emoji_hash);
    assert_eq!(state2.emoji_fingerprints(), state3.emoji_fingerprints());
    // Повторное раскрытие отвергается.
    assert_eq!(
        call2.receive_inbound_message(&reveal3).unwrap_err().code(),
        ErrorCode::InvalidBroadcastNotInReveal
    );

    let e = call2.encrypt(1, b"hello", 0, &mut rng, now).unwrap();
    let e2 = call2.encrypt(1, b"hello", 0, &mut rng, now).unwrap();
    assert_ne!(e, b"hello");
    assert!(call2.decrypt(2, 1, &e, now).is_err());
    assert!(call3.decrypt(1, 1, &e, now).is_err());
    assert_eq!(call3.decrypt(2, 1, &e, now).unwrap(), b"hello");
    assert!(call3.decrypt(2, 1, &e, now).is_err());

    let hel_x = call2.encrypt(1, b"hello world", 3, &mut rng, now).unwrap();
    assert!(hel_x.starts_with(b"hel"));
    assert!(!hel_x.starts_with(b"hello wo"));
    assert_eq!(call3.decrypt(2, 1, &hel_x, now).unwrap(), b"hello world");

    let block3 = server(call2.create_change_state_block(&state23, &mut rng).unwrap());
    call3.apply_block(&block3, &mut rng, now).unwrap();
    assert!(call3.decrypt(2, 1, &e, now).is_err());
    assert_eq!(call3.decrypt(2, 1, &e2, now).unwrap(), b"hello");
    let bye = call3.encrypt(1, b"bye", 0, &mut rng, now).unwrap();
    assert_eq!(call2.decrypt(3, 1, &bye, now).unwrap(), b"bye");

    // Через 10 с старая эпоха забывается: пакет только со старым ключом не расшифровать.
    let old = call2.encrypt(1, b"old epoch", 0, &mut rng, now).unwrap();
    let later = Timestamp::from_millis(now.as_millis() + 10_001);
    assert_eq!(
        call3.decrypt(2, 1, &old, later).unwrap_err().code(),
        ErrorCode::DecryptUnknownEpoch
    );
}

#[test]
fn packet_errors() {
    let mut rng = DeterministicRng::new(b"call-packet-errors");
    let now = Timestamp::from_millis(5);
    let a = PrivateKey::generate(&mut rng);
    let b = PrivateKey::generate(&mut rng);
    let state = CallState {
        height: 0,
        participants: vec![participant(1, &a), participant(2, &b)],
    };
    let zero =
        server(Call::create_zero_block(&a, Arc::new(state.to_group_state()), &mut rng).unwrap());
    let mut call_a = Call::create(1, a, &zero, &mut rng, now).unwrap();
    let mut call_b = Call::create(2, b, &zero, &mut rng, now).unwrap();

    assert_eq!(
        call_a
            .encrypt(1024, b"x", 0, &mut rng, now)
            .unwrap_err()
            .code(),
        ErrorCode::InvalidCallChannelId
    );
    assert!(call_a.encrypt(0, b"x", 2, &mut rng, now).is_err());

    let packet = call_a.encrypt(7, b"payload", 2, &mut rng, now).unwrap();
    // Любой испорченный байт после открытого префикса — ошибка, не паника.
    for i in 2..packet.len() {
        let mut bad = packet.clone();
        bad[i] ^= 0x40;
        assert!(call_b.decrypt(1, 7, &bad, now).is_err(), "byte {i}");
    }
    for cut in 0..packet.len() {
        assert!(call_b.decrypt(1, 7, &packet[..cut], now).is_err());
    }
    assert_eq!(call_b.decrypt(1, 7, &packet, now).unwrap(), b"payload");
}

/// Модель звонка из TestBlockchain.cpp: сервер, участники, синхронизация блоков и рассылок.
struct CallTester {
    users: Vec<User>,
    bt: ServerBlockchain,
    rng: DeterministicRng,
    now: Timestamp,
}

struct User {
    user_id: i64,
    key: PrivateKey,
    call: Option<Call>,
    in_call: bool,
    height: Height,
}

impl CallTester {
    fn new(n: usize) -> CallTester {
        let mut rng = DeterministicRng::new(b"call-tester");
        let users = (0..n)
            .map(|i| User {
                user_id: i as i64 + 1,
                key: PrivateKey::generate(&mut rng),
                call: None,
                in_call: false,
                height: Height {
                    height: -1,
                    broadcast_height: -1,
                },
            })
            .collect();
        CallTester {
            users,
            bt: ServerBlockchain::new(),
            rng,
            now: Timestamp::from_millis(0),
        }
    }

    fn make_state(&self, ids: &[usize]) -> CallState {
        CallState {
            height: 0,
            participants: ids
                .iter()
                .map(|&i| participant(self.users[i].user_id, &self.users[i].key))
                .collect(),
        }
    }

    fn start_user(&mut self, i: usize) {
        let height = self.bt.get_height();
        let user = &mut self.users[i];
        assert!(user.call.is_none() && !user.in_call);
        user.in_call = true;
        user.height = height;
    }

    fn stop_user(&mut self, i: usize) {
        let user = &mut self.users[i];
        assert!(user.call.is_some() && user.in_call);
        user.in_call = false;
        user.call = None;
    }

    fn start_call(&mut self, ids: &[usize]) {
        let state = self.make_state(ids);
        let zero_block = Call::create_zero_block(
            &self.users[ids[0]].key,
            Arc::new(state.to_group_state()),
            &mut self.rng,
        )
        .unwrap();
        for &id in ids {
            self.start_user(id);
        }
        self.bt.try_apply_block(&zero_block).unwrap();
    }

    fn update_call(&mut self, admin: usize, ids: &[usize]) {
        let state = self.make_state(ids);
        let block = self.users[admin]
            .call
            .as_ref()
            .unwrap()
            .create_change_state_block(&state, &mut self.rng)
            .unwrap();
        let set: BTreeSet<usize> = ids.iter().copied().collect();
        for i in 0..self.users.len() {
            if set.contains(&i) {
                if self.users[i].call.is_none() {
                    self.start_user(i);
                }
            } else if self.users[i].call.is_some() {
                self.stop_user(i);
            }
        }
        self.bt.try_apply_block(&block).unwrap();
    }

    fn user_full_sync(&mut self, i: usize) {
        if !self.users[i].in_call {
            return;
        }
        if self.users[i].call.is_none() {
            self.users[i].height.height += 1;
            let block = self
                .bt
                .get_block(self.users[i].height.height as usize, 0)
                .unwrap();
            let user = &mut self.users[i];
            user.call = Some(
                Call::create(
                    user.user_id,
                    user.key.clone(),
                    &block,
                    &mut self.rng,
                    self.now,
                )
                .unwrap(),
            );
        }
        loop {
            let height = self.bt.get_height();
            let user = &mut self.users[i];
            let call = user.call.as_mut().unwrap();
            if user.height.height != height.height {
                user.height.height += 1;
                let block = self.bt.get_block(user.height.height as usize, 0).unwrap();
                call.apply_block(&block, &mut self.rng, self.now).unwrap();
                continue;
            }
            assert!(user.height.broadcast_height <= height.broadcast_height);
            if user.height.broadcast_height == height.broadcast_height {
                break;
            }
            user.height.broadcast_height += 1;
            let message = self
                .bt
                .get_block(user.height.broadcast_height as usize, 1)
                .unwrap();
            call.receive_inbound_message(&message).unwrap();
        }
    }

    fn full_sync(&mut self) {
        for i in 0..self.users.len() {
            self.user_full_sync(i);
        }
    }

    fn full_send(&mut self) {
        for i in 0..self.users.len() {
            let Some(call) = self.users[i].call.as_mut() else {
                continue;
            };
            let messages = call.pull_outbound_messages().unwrap();
            if messages.is_empty() {
                continue;
            }
            assert_eq!(messages.len(), 1, "Wrong number of messages");
            self.bt.try_apply_broadcast(&messages[0]).unwrap();
        }
    }

    fn check_shared_key(&mut self) {
        self.full_sync();
        let keys: BTreeSet<Vec<u8>> = self
            .users
            .iter()
            .filter(|u| u.in_call)
            .map(|u| u.call.as_ref().unwrap().shared_key().unwrap().to_vec())
            .collect();
        assert_eq!(keys.len(), 1, "key differs");
        assert!(!keys.iter().next().unwrap().is_empty());
    }

    fn check_emoji_hash(&mut self) {
        self.full_send();
        self.full_sync();
        self.full_send();
        self.full_sync();
        let hashes: BTreeSet<Vec<u8>> = self
            .users
            .iter()
            .filter(|u| u.in_call)
            .map(|u| {
                u.call
                    .as_ref()
                    .unwrap()
                    .get_verification_state()
                    .unwrap()
                    .emoji_hash
                    .expect("emoji hash is missing")
            })
            .collect();
        assert_eq!(hashes.len(), 1, "emoji hash differs");
        let server_hash = self
            .bt
            .broadcast_chain()
            .get_verification_state()
            .emoji_hash
            .unwrap();
        assert!(hashes.contains(&server_hash));
    }
}

#[test]
fn e2e_blockchain_call() {
    let mut ct = CallTester::new(10);
    ct.start_call(&[0, 1, 2]);
    ct.check_shared_key();
    ct.check_emoji_hash();
    ct.update_call(0, &[0, 3, 4, 5]);
    ct.check_shared_key();
    ct.check_emoji_hash();
    ct.update_call(3, &[3, 4, 6, 7, 8, 9]);
    ct.check_shared_key();
    ct.check_emoji_hash();
}
