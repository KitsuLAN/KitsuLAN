// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// tde2e/test/blockchain.cpp (BlockchainValidation.*), MiniBlockchain.Basic из tde2e/test/e2e.cpp;
// помощники BlockBuilder и BlockchainTester — из td/e2e/TestBlockchain.{h,cpp} (без доказательств
// хранилища и журнала).

use std::sync::Arc;

use kitsulan_e2e::blockchain::{KeyValueState, flags::ALL_PERMISSIONS};
use kitsulan_e2e::crypto::sha256;
use kitsulan_e2e::{
    Block, Blockchain, Change, ClientBlockchain, DeterministicRng, ErrorCode, GroupParticipant,
    GroupSharedKey, GroupState, PrivateKey, PublicKey, ServerBlockchain, Signature,
    ValidateOptions,
};

#[derive(Default)]
struct BlockBuilder {
    block: Block,
    kv_state: KeyValueState,
    has_hash_proof: bool,
}

fn make_group_state(users: Vec<GroupParticipant>, external_permissions: i32) -> Arc<GroupState> {
    Arc::new(GroupState {
        participants: users,
        external_permissions,
    })
}

fn make_shared_key(user_ids: &[i64]) -> Arc<GroupSharedKey> {
    if user_ids.is_empty() {
        return Arc::new(GroupSharedKey::default());
    }
    Arc::new(GroupSharedKey {
        ek: PublicKey::default(),
        encrypted_shared_key: b"dummy".to_vec(),
        dest_user_id: user_ids.to_vec(),
        dest_header: vec![b"??".to_vec(); user_ids.len()],
        dest_kem_ciphertext: Vec::new(),
    })
}

fn p(user_id: i64, flags: i32, key: &PrivateKey) -> GroupParticipant {
    GroupParticipant::new(user_id, flags, key.public_key())
}

impl BlockBuilder {
    fn new() -> BlockBuilder {
        BlockBuilder::default()
    }

    fn with_height(mut self, height: i32) -> Self {
        self.block.height = height;
        self
    }

    fn with_block_hash(mut self, hash: [u8; 32]) -> Self {
        self.block.prev_block_hash = hash;
        self
    }

    fn with_previous_block(self, previous: &Block) -> Self {
        let hash = previous.calc_hash().unwrap();
        self.with_height(previous.height + 1).with_block_hash(hash)
    }

    fn with_public_key(mut self, key: &PrivateKey) -> Self {
        self.block.signature_public_key = Some(key.public_key());
        self
    }

    fn set_value(mut self, key: &str, value: &str) -> Self {
        let key = sha256(key.as_bytes());
        self.kv_state.set_value(&key, value.as_bytes()).unwrap();
        self.block.state_proof.kv_hash = self.kv_state.get_hash();
        self.block.changes.push(Change::SetValue {
            key: key.to_vec(),
            value: value.as_bytes().to_vec(),
        });
        self.has_hash_proof = true;
        self
    }

    fn with_group_state(
        mut self,
        users: Vec<GroupParticipant>,
        in_changes: bool,
        in_proof: bool,
        external_permissions: i32,
    ) -> Self {
        let state = make_group_state(users, external_permissions);
        if in_changes {
            self.block
                .changes
                .push(Change::SetGroupState(state.clone()));
        }
        if in_proof {
            self.block.state_proof.group_state = Some(state);
        }
        self
    }

    fn with_shared_key(self, user_ids: &[i64], in_changes: bool, in_proof: bool) -> Self {
        self.with_shared_key_ref(make_shared_key(user_ids), in_changes, in_proof)
    }

    fn with_shared_key_ref(
        mut self,
        shared_key: Arc<GroupSharedKey>,
        in_changes: bool,
        in_proof: bool,
    ) -> Self {
        if in_changes {
            self.block
                .changes
                .push(Change::SetSharedKey(shared_key.clone()));
        }
        if in_proof {
            self.block.state_proof.shared_key = Some(shared_key);
        }
        self
    }

    fn fill_hash_proof(&mut self) {
        if !self.has_hash_proof {
            self.has_hash_proof = true;
            self.block.state_proof.kv_hash = KeyValueState::default().get_hash();
        }
    }

    fn build(self, key: &PrivateKey) -> Block {
        let mut this = self.with_public_key(key);
        this.fill_hash_proof();
        this.block.sign_inplace(key).unwrap();
        this.block
    }

    fn build_zero_sign(mut self) -> Block {
        self.fill_hash_proof();
        self.block.signature = Signature::default();
        self.block
    }
}

/// Блок применяется и к серверной цепочке (полная проверка), и к клиентской; ответы должны
/// совпасть.
#[derive(Default)]
struct BlockchainTester {
    server: ServerBlockchain,
    client: ClientBlockchain,
}

impl BlockchainTester {
    fn apply(&mut self, block: &Block) -> Result<(), kitsulan_e2e::Error> {
        let bytes = block.to_tl_serialized().unwrap();
        let server = self.server.try_apply_block(&bytes).map(|_| ());
        let client = self.client.try_apply_block(&bytes).map(|_| ());
        assert_eq!(
            server.is_err(),
            client.is_err(),
            "server and client differ: {server:?} vs {client:?}"
        );
        server
    }

    fn expect_ok(&mut self, block: &Block) {
        if let Err(err) = self.apply(block) {
            panic!("unexpected error {err}");
        }
    }

    fn expect_error(&mut self, code: ErrorCode, block: &Block) {
        match self.apply(block) {
            Ok(()) => panic!("unexpected Ok, expected {code}"),
            Err(err) => {
                if code != ErrorCode::Any {
                    assert_eq!(err.code(), code, "{err}");
                }
            }
        }
    }
}

fn keys() -> (PrivateKey, PrivateKey, PrivateKey) {
    let mut rng = DeterministicRng::new(b"blockchain-tests");
    (
        PrivateKey::generate(&mut rng),
        PrivateKey::generate(&mut rng),
        PrivateKey::generate(&mut rng),
    )
}

type BB = BlockBuilder;

#[test]
fn zero_block() {
    let (alice, bob, _) = keys();
    // Valid: нулевой блок с составом.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![p(1, ALL_PERMISSIONS, &alice)], true, false, 0)
        .build(&alice);
    BlockchainTester::default().expect_ok(&block);

    // Valid: состав только в доказательстве.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .set_value("a", "b")
        .with_group_state(vec![], false, true, 7)
        .with_shared_key(&[], false, true)
        .build(&alice);
    BlockchainTester::default().expect_ok(&block);

    // Invalid: неверная высота.
    let block = BB::new()
        .with_height(1)
        .with_block_hash([0; 32])
        .with_group_state(vec![], true, false, 0)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockHeightMismatch, &block);

    // Invalid: неверный хеш.
    let mut hash = [0u8; 32];
    hash[0] = 1;
    let block = BB::new()
        .with_height(0)
        .with_block_hash(hash)
        .with_group_state(vec![], true, false, 0)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockHashMismatch, &block);

    // Invalid: нулевая подпись.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![], true, false, 0)
        .with_public_key(&alice)
        .build_zero_sign();
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidSignature, &block);

    // Invalid: нет доказательства состава.
    let block = BB::new()
        .with_height(0)
        .set_value("a", "b")
        .with_block_hash([0; 32])
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidStateProofGroup, &block);

    // Invalid: чужой user_id в доказательстве состава.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .set_value("a", "b")
        .with_group_state(vec![p(1, 3, &alice)], false, true, 0)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidStateProofGroup, &block);

    // Invalid: в составе другой человек.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![p(2, 3, &bob)], true, false, 0)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Invalid: состав и в изменениях, и в доказательстве.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![p(1, 3, &alice)], true, true, 0)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidStateProofGroup, &block);

    // Invalid: повтор user_id.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![p(1, 1, &alice), p(1, 1, &bob)], true, false, 0)
        .with_shared_key(&[1], true, false)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidGroupState, &block);

    // Invalid: повтор ключа.
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .with_group_state(vec![p(1, 1, &alice), p(2, 1, &alice)], true, false, 0)
        .with_shared_key(&[1], true, false)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidGroupState, &block);
}

#[test]
fn group_state_changes() {
    let (alice, bob, carol) = keys();
    let minus_one = Block::default();
    let zero_block = BB::new()
        .with_previous_block(&minus_one)
        .with_group_state(vec![p(1, 1, &alice), p(2, 2, &bob)], true, false, 3)
        .with_shared_key(&[1, 2], true, false)
        .build(&alice);
    let with_zero = || {
        let mut bt = BlockchainTester::default();
        bt.expect_ok(&zero_block);
        bt
    };

    // Valid: нулевой блок.
    with_zero();

    // Invalid: удаление без прав.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(vec![p(1, 1, &alice)], true, false, 0)
        .with_shared_key(&[1], true, false)
        .build(&alice);
    with_zero().expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Invalid: добавление без прав.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(vec![p(3, 2, &carol)], true, false, 0)
        .with_shared_key(&[3], true, false)
        .build(&bob);
    with_zero().expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Invalid: повышение прав.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(vec![p(1, 3, &alice), p(2, 2, &bob)], true, false, 0)
        .with_shared_key(&[1, 2], true, false)
        .build(&alice);
    with_zero().expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Valid: новый общий ключ.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(vec![p(1, 1, &alice), p(2, 2, &bob)], true, false, 0)
        .with_shared_key(&[1, 2], true, false)
        .build(&alice);
    with_zero().expect_ok(&block);

    // Invalid: вышел сам и сменил ключ.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(vec![p(1, 1, &alice)], true, false, 0)
        .with_shared_key(&[1], true, false)
        .build(&bob);
    with_zero().expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Valid: вход самому.
    let block = BB::new()
        .with_previous_block(&zero_block)
        .with_group_state(
            vec![p(1, 1, &alice), p(2, 2, &bob), p(3, 2, &carol)],
            true,
            false,
            0,
        )
        .with_shared_key(&[1, 2, 3], true, false)
        .build(&carol);
    with_zero().expect_ok(&block);

    // Invalid: вход самому без внешних прав.
    let zero_without_external = BB::new()
        .with_previous_block(&minus_one)
        .with_group_state(vec![p(1, 1, &alice), p(2, 2, &bob)], true, false, 0)
        .with_shared_key(&[1, 2], true, false)
        .build(&alice);
    let mut bt = BlockchainTester::default();
    bt.expect_ok(&zero_without_external);
    let block = BB::new()
        .with_previous_block(&zero_without_external)
        .with_group_state(
            vec![p(1, 1, &alice), p(2, 2, &bob), p(3, 0, &carol)],
            true,
            false,
            0,
        )
        .with_shared_key(&[1, 2, 3], true, false)
        .build(&carol);
    bt.expect_error(ErrorCode::InvalidBlockNoPermissions, &block);

    // Invalid: общий ключ — не то число участников.
    let block = BB::new()
        .with_previous_block(&minus_one)
        .with_group_state(vec![p(1, 1, &alice), p(2, 2, &bob)], true, false, 0)
        .with_shared_key(&[1], true, false)
        .build(&alice);
    BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidSharedSecret, &block);

    let bad_key = |ids: Vec<i64>, headers: usize| {
        Arc::new(GroupSharedKey {
            ek: PublicKey::default(),
            encrypted_shared_key: b"dummy".to_vec(),
            dest_user_id: ids,
            dest_header: vec![b"??".to_vec(); headers],
            dest_kem_ciphertext: Vec::new(),
        })
    };
    // Invalid: общий ключ — разное число участников и заголовков; повтор; чужой участник.
    for key in [
        bad_key(vec![1, 2], 3),
        bad_key(vec![1, 1], 2),
        bad_key(vec![1, 3], 2),
    ] {
        let block = BB::new()
            .with_previous_block(&minus_one)
            .with_group_state(vec![p(1, 1, &alice), p(2, 2, &bob)], true, false, 0)
            .with_shared_key_ref(key, true, false)
            .build(&alice);
        BlockchainTester::default()
            .expect_error(ErrorCode::InvalidBlockInvalidSharedSecret, &block);
    }

    // Invalid: состав — повтор участника, повтор ключа.
    for users in [
        vec![p(1, 1, &alice), p(1, 2, &bob)],
        vec![p(1, 1, &alice), p(2, 2, &alice)],
    ] {
        let block = BB::new()
            .with_previous_block(&minus_one)
            .with_group_state(users, true, false, 0)
            .build(&alice);
        BlockchainTester::default().expect_error(ErrorCode::InvalidBlockInvalidGroupState, &block);
    }
}

// MiniBlockchain.Basic: блоки со значениями, полная проверка хеша хранилища.
#[test]
fn mini_blockchain() {
    let (alice, _, _) = keys();
    let mut remote = Blockchain::create_empty();
    let mut local = Blockchain::create_empty();
    let block = local.set_value(&[b'a'; 32], b"b", &alice).unwrap();
    remote
        .try_apply_block(block.clone(), ValidateOptions::default())
        .unwrap();
    local
        .try_apply_block(block, ValidateOptions::default())
        .unwrap();
    let block = local.set_value(&[b'b'; 32], b"c", &alice).unwrap();
    remote
        .try_apply_block(block.clone(), ValidateOptions::default())
        .unwrap();
    local
        .try_apply_block(block, ValidateOptions::default())
        .unwrap();
    assert_eq!(remote.last_block_hash(), local.last_block_hash());
    assert_eq!(
        remote
            .state()
            .key_value_state()
            .get_value(&[b'a'; 32])
            .unwrap(),
        b"b"
    );
}

// E2E_Blockchain.Base без доказательств хранилища: значения и права на их запись. Клиент знает
// только хеш хранилища, поэтому блоки строятся по полной цепочке сервера.
#[test]
fn base() {
    let (pk, pk2, _) = keys();
    let a = sha256(b"a");
    let mut server = ServerBlockchain::new();
    let mut client = ClientBlockchain::create_empty();
    let mut apply = |changes: Vec<Change>, key: &PrivateKey| {
        let block = server
            .get_blockchain()
            .build_block(changes, key)?
            .to_tl_serialized()?;
        server.try_apply_block(&block)?;
        client.try_apply_block(&block).map(|_| ())
    };
    apply(
        vec![
            Change::SetValue {
                key: a.to_vec(),
                value: b"hello a".to_vec(),
            },
            Change::SetGroupState(make_group_state(vec![p(2, ALL_PERMISSIONS, &pk2)], 0)),
        ],
        &pk2,
    )
    .unwrap();
    // Не участник без внешних прав писать не может.
    assert!(
        apply(
            vec![Change::SetValue {
                key: a.to_vec(),
                value: b"hello b".to_vec(),
            }],
            &pk,
        )
        .is_err()
    );
    apply(
        vec![Change::SetValue {
            key: a.to_vec(),
            value: b"hello b".to_vec(),
        }],
        &pk2,
    )
    .unwrap();
    assert_eq!(client.get_value(&a).unwrap(), b"hello b");
    assert_eq!(
        server
            .get_blockchain()
            .state()
            .key_value_state()
            .get_value(&a)
            .unwrap(),
        b"hello b"
    );
}

#[test]
fn block_roundtrip_and_magic() {
    let (alice, bob, _) = keys();
    let block = BB::new()
        .with_height(0)
        .with_block_hash([0; 32])
        .set_value("k", "v")
        .with_group_state(vec![p(1, 3, &alice), p(2, 1, &bob)], true, false, 3)
        .with_shared_key(&[1, 2], true, false)
        .build(&alice);
    let bytes = block.to_tl_serialized().unwrap();
    assert_eq!(Block::from_tl_serialized(&bytes).unwrap(), block);
    let server = kitsulan_e2e::from_local_to_server(bytes.clone()).unwrap();
    assert!(kitsulan_e2e::is_from_server(&server));
    assert!(!kitsulan_e2e::is_from_server(&bytes));
    assert!(kitsulan_e2e::from_server_to_local(bytes.clone()).is_err());
    assert_eq!(kitsulan_e2e::from_server_to_local(server).unwrap(), bytes);
    for cut in 0..bytes.len() {
        assert!(Block::from_tl_serialized(&bytes[..cut]).is_err());
    }
    let mut extra = bytes.clone();
    extra.extend_from_slice(&[0; 4]);
    assert!(Block::from_tl_serialized(&extra).is_err());
}
