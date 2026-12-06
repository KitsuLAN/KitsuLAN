// SPDX-License-Identifier: AGPL-3.0-or-later
// Сверка с настоящим tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software
// License 1.0): тот же сценарий, что в interop/harness.cpp, с обеих сторон.
//
// - `cpp_material_is_accepted`: материал, который сделал C++ (`harness gen`), Rust принимает,
//   расшифровывает и получает те же ключи, подписи, слова, эмодзи и общие ключи звонка.
// - `rust_material_matches_fixture`: материал Rust (детерминированный генератор) совпадает с
//   tests/fixtures/rust_material.txt — его проверяет `harness check`. После изменений ядра файл
//   пересоздаётся с `E2E_BLESS=1` и снова проверяется в C++ (interop/README.md).

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::sync::Arc;

use kitsulan_e2e::blockchain::flags;
use kitsulan_e2e::crypto::sha256;
use kitsulan_e2e::emoji::emoji_fingerprints;
use kitsulan_e2e::message_encryption::{
    decrypt_data, decrypt_header, encrypt_data, encrypt_data_deterministic, encrypt_header,
};
use kitsulan_e2e::mnemonic::generate_verification_words;
use kitsulan_e2e::{
    Block, Blockchain, Call, CallVerificationChain, Change, DeterministicRng, GroupParticipant,
    GroupState, PrivateKey, PublicKey, Signature, Timestamp, ValidateOptions, from_local_to_server,
    from_server_to_local,
};

const KEY_COUNT: usize = 4;
const USER_BASE: i64 = 100;

struct Material {
    lines: Vec<(String, Vec<u8>)>,
}

impl Material {
    fn new() -> Material {
        Material { lines: Vec::new() }
    }

    fn parse(text: &str) -> Material {
        let mut lines = Vec::new();
        for line in text.lines() {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let (name, value) = line.split_once(' ').unwrap_or((line, ""));
            lines.push((name.to_owned(), hex::decode(value).unwrap()));
        }
        Material { lines }
    }

    fn put(&mut self, name: impl Into<String>, value: &[u8]) {
        self.lines.push((name.into(), value.to_vec()));
    }

    fn put_int(&mut self, name: impl Into<String>, value: i64) {
        self.put(name, value.to_string().as_bytes());
    }

    fn has(&self, name: &str) -> bool {
        self.lines.iter().any(|(n, _)| n == name)
    }

    fn get(&self, name: &str) -> &[u8] {
        self.lines
            .iter()
            .find(|(n, _)| n == name)
            .map(|(_, v)| &v[..])
            .unwrap_or_else(|| panic!("missing {name}"))
    }

    fn get_int(&self, name: &str) -> i64 {
        std::str::from_utf8(self.get(name))
            .unwrap()
            .parse()
            .unwrap()
    }

    fn render(&self, header: &str) -> String {
        let mut out = format!("# {header}\n");
        for (name, value) in &self.lines {
            writeln!(out, "{name} {}", hex::encode(value)).unwrap();
        }
        out
    }
}

/// Счётчик проверок: ошибки собираются, чтобы увидеть все сразу.
#[derive(Default)]
struct Checks {
    count: usize,
    failures: Vec<String>,
}

impl Checks {
    fn check(&mut self, ok: bool, what: impl Into<String>) {
        self.count += 1;
        if !ok {
            self.failures.push(what.into());
        }
    }

    fn finish(self, what: &str) {
        assert!(
            self.failures.is_empty(),
            "{what}: {} of {} checks failed:\n{}",
            self.failures.len(),
            self.count,
            self.failures.join("\n")
        );
        eprintln!("{what}: {} checks passed", self.count);
    }
}

fn key_by_index(i: usize) -> PrivateKey {
    PrivateKey::from_bytes(&sha256(format!("kitsulan-e2e-interop/key/{i}").as_bytes()))
}

fn server(local: Vec<u8>) -> Vec<u8> {
    from_local_to_server(local).unwrap()
}

fn local(server: &[u8]) -> Vec<u8> {
    from_server_to_local(server.to_vec()).unwrap()
}

fn emoji_string(emoji_hash: &[u8]) -> String {
    emoji_fingerprints(emoji_hash)
        .map(|e| e.join(" "))
        .unwrap_or_default()
}

fn raw_public_keys() -> Vec<[u8; 32]> {
    let mut keys: Vec<[u8; 32]> = (0..6)
        .map(|k| sha256(format!("kitsulan-e2e-interop/raw-point/{k}").as_bytes()))
        .collect();
    keys.push([0; 32]);
    let mut one = [0u8; 32];
    one[0] = 1;
    keys.push(one);
    let mut minus_one = [0xffu8; 32];
    minus_one[0] = 0xec;
    minus_one[31] = 0x7f;
    keys.push(minus_one);
    let mut high = [0x11u8; 32];
    high[31] = 0xf1;
    keys.push(high);
    keys
}

struct MessageCase {
    secret: [u8; 32],
    data: Vec<u8>,
    extra: Vec<u8>,
}

fn message_cases() -> Vec<MessageCase> {
    [0usize, 1, 15, 16, 17, 31, 32, 100, 1000]
        .iter()
        .enumerate()
        .map(|(k, &size)| MessageCase {
            secret: sha256(format!("secret/{k}").as_bytes()),
            data: (0..size).map(|i| ((i * 7 + k) & 0xff) as u8).collect(),
            extra: if k % 2 == 1 {
                b"extra-data".to_vec()
            } else {
                Vec::new()
            },
        })
        .collect()
}

fn kv_key(k: usize) -> [u8; 32] {
    sha256(format!("kv/{}", k % 9).as_bytes())
}

fn kv_value(k: usize) -> Vec<u8> {
    vec![b'a' + k as u8; k * 13 % 300]
}

fn kv_group_change() -> Vec<Change> {
    vec![Change::SetGroupState(Arc::new(GroupState {
        participants: vec![
            GroupParticipant::new(
                USER_BASE,
                flags::ALL_PERMISSIONS,
                key_by_index(0).public_key(),
            ),
            GroupParticipant::new(
                USER_BASE + 1,
                flags::SET_VALUE,
                key_by_index(1).public_key(),
            ),
        ],
        external_permissions: 0,
    }))]
}

struct Scenario {
    prefix: &'static str,
    version: i32,
    key_offset: usize,
}

const SCENARIOS: [Scenario; 2] = [
    Scenario {
        prefix: "call",
        version: 0,
        key_offset: 0,
    },
    Scenario {
        prefix: "v1",
        version: 1,
        key_offset: 4,
    },
];

fn api_state(sc: &Scenario, ids: &[usize]) -> Arc<GroupState> {
    Arc::new(GroupState {
        participants: ids
            .iter()
            .map(|&i| GroupParticipant {
                user_id: USER_BASE + i as i64,
                flags: 3,
                public_key: key_by_index(sc.key_offset + i).public_key(),
                version: sc.version,
                kem: None,
            })
            .collect(),
        external_permissions: flags::ADD_USERS | flags::REMOVE_USERS,
    })
}

struct Env {
    rng: DeterministicRng,
    now: Timestamp,
}

fn make_call(sc: &Scenario, i: usize, server_block: &[u8], env: &mut Env) -> Call {
    Call::create(
        USER_BASE + i as i64,
        key_by_index(sc.key_offset + i),
        server_block,
        &mut env.rng,
        env.now,
    )
    .unwrap()
}

const PACKET_CASES: [(usize, i32, usize, usize); 8] = [
    (1, 0, 0, 0),
    (1, 1, 0, 1),
    (1, 1, 3, 15),
    (1, 2, 1, 16),
    (1, 0, 16, 100),
    (1, 1023, 10, 1000),
    (3, 5, 0, 33),
    (3, 5, 4, 64),
];

// ------------------------------------------------------------------ генерация (как harness gen)

fn gen_basic(m: &mut Material, env: &mut Env) {
    for i in 0..KEY_COUNT {
        let key = key_by_index(i);
        let pfx = format!("key.{i}");
        m.put(format!("{pfx}.private"), &key.to_bytes()[..]);
        m.put(format!("{pfx}.public"), key.public_key().as_bytes());
        let message = format!("message {i}");
        m.put(format!("{pfx}.message"), message.as_bytes());
        m.put(
            format!("{pfx}.signature"),
            key.sign(message.as_bytes()).as_bytes(),
        );
        for j in 0..KEY_COUNT {
            let shared = key
                .compute_shared_secret(&key_by_index(j).public_key())
                .unwrap();
            m.put(format!("shared.{i}.{j}"), &shared[..]);
        }
    }

    let key0 = key_by_index(0);
    for (k, raw) in raw_public_keys().iter().enumerate() {
        m.put(format!("raw.{k}.public"), raw);
        match key0.compute_shared_secret(&PublicKey::from_bytes(*raw)) {
            Ok(shared) => m.put(format!("raw.{k}.shared"), &shared[..]),
            Err(_) => m.put(format!("raw.{k}.shared"), b"error"),
        }
    }

    for (k, c) in message_cases().iter().enumerate() {
        let pfx = format!("msg.{k}");
        m.put(format!("{pfx}.secret"), &c.secret);
        m.put(format!("{pfx}.data"), &c.data);
        m.put(format!("{pfx}.extra"), &c.extra);
        let encrypted = encrypt_data(&c.data, &c.secret, &c.extra, &mut env.rng).unwrap();
        m.put(format!("{pfx}.encrypted"), &encrypted.data);
        m.put(format!("{pfx}.large_msg_id"), &encrypted.large_msg_id);
        let deterministic = encrypt_data_deterministic(&c.data, &c.secret, &c.extra).unwrap();
        m.put(format!("{pfx}.deterministic"), &deterministic.data);
        let header = sha256(format!("header/{k}").as_bytes());
        m.put(format!("{pfx}.header"), &header);
        m.put(
            format!("{pfx}.encrypted_header"),
            &encrypt_header(&header, &encrypted.data, &c.secret).unwrap(),
        );
    }

    for k in 0..4 {
        let data = sha256(format!("words/{k}").as_bytes());
        m.put(format!("words.{k}.data"), &data);
        m.put(
            format!("words.{k}.words"),
            generate_verification_words(&data).join(" ").as_bytes(),
        );
        let emoji_hash: Vec<u8> = (0..64).map(|i| data[i % 32] ^ i as u8).collect();
        m.put(format!("emoji.{k}.hash"), &emoji_hash);
        m.put(
            format!("emoji.{k}.emoji"),
            emoji_string(&emoji_hash).as_bytes(),
        );
    }

    let mut chain = Blockchain::create_empty();
    for k in 0..12 {
        let block = chain
            .set_value(&kv_key(k), &kv_value(k), &key_by_index(k % 2))
            .unwrap();
        m.put(format!("kv.block.{k}"), &block.to_tl_serialized().unwrap());
        chain
            .try_apply_block(block, ValidateOptions::default())
            .unwrap();
        if k == 3 {
            let group_block = chain
                .build_block(kv_group_change(), &key_by_index(0))
                .unwrap();
            m.put("kv.group_block", &group_block.to_tl_serialized().unwrap());
            chain
                .try_apply_block(group_block, ValidateOptions::default())
                .unwrap();
        }
    }
    m.put("kv.final_hash", &chain.state().key_value_state().get_hash());
}

fn gen_call(m: &mut Material, sc: &Scenario, env: &mut Env) {
    let pfx = sc.prefix;
    let mut blocks: Vec<Vec<u8>> = Vec::new();
    let mut calls: BTreeMap<usize, Call> = BTreeMap::new();

    fn record(
        m: &mut Material,
        pfx: &str,
        h: usize,
        blocks: &[Vec<u8>],
        calls: &BTreeMap<usize, Call>,
    ) {
        m.put(format!("{pfx}.block.{h}"), &blocks[h]);
        let mut words_done = false;
        for (i, call) in calls {
            if call.get_status().is_err() {
                continue;
            }
            m.put(
                format!("{pfx}.shared_key.{h}.{}", USER_BASE + *i as i64),
                &call.shared_key().unwrap(),
            );
            if !words_done {
                m.put(
                    format!("{pfx}.words.{h}"),
                    call.get_verification_words()
                        .unwrap()
                        .words
                        .join(" ")
                        .as_bytes(),
                );
                words_done = true;
            }
        }
    }
    let apply_all = |calls: &mut BTreeMap<usize, Call>, block: &[u8], env: &mut Env| {
        for call in calls.values_mut() {
            if call.get_status().is_ok() {
                let _ = call.apply_block(block, &mut env.rng, env.now);
            }
        }
    };

    blocks.push(server(
        Call::create_zero_block(
            &key_by_index(sc.key_offset),
            api_state(sc, &[0]),
            &mut env.rng,
        )
        .unwrap(),
    ));
    calls.insert(0, make_call(sc, 0, &blocks[0], env));
    record(m, pfx, 0, &blocks, &calls);

    for i in 1..=2 {
        let own = GroupParticipant {
            user_id: USER_BASE + i as i64,
            flags: 3,
            public_key: key_by_index(sc.key_offset + i).public_key(),
            version: sc.version,
            kem: None,
        };
        let block = server(
            Call::create_self_add_block(
                &key_by_index(sc.key_offset + i),
                blocks.last().unwrap(),
                &own,
                &mut env.rng,
            )
            .unwrap(),
        );
        apply_all(&mut calls, &block, env);
        blocks.push(block);
        let call = make_call(sc, i, blocks.last().unwrap(), env);
        calls.insert(i, call);
        record(m, pfx, blocks.len() - 1, &blocks, &calls);
    }

    let block3 = server(
        calls[&1]
            .build_change_state(api_state(sc, &[1, 2, 3]), &mut env.rng)
            .unwrap(),
    );
    apply_all(&mut calls, &block3, env);
    blocks.push(block3);
    let call = make_call(sc, 3, &blocks[3], env);
    calls.insert(3, call);
    record(m, pfx, 3, &blocks, &calls);
    assert!(calls[&0].get_status().is_err());

    if sc.version != 0 {
        return;
    }

    for (k, &(sender, channel, prefix, size)) in PACKET_CASES.iter().enumerate() {
        let plain: Vec<u8> = (0..size).map(|i| ((i * 31 + k) & 0xff) as u8).collect();
        let packet = calls
            .get_mut(&sender)
            .unwrap()
            .encrypt(channel, &plain, prefix, &mut env.rng, env.now)
            .unwrap();
        let p = format!("pkt.{k}");
        m.put_int(format!("{p}.sender"), USER_BASE + sender as i64);
        m.put_int(format!("{p}.channel"), channel as i64);
        m.put_int(format!("{p}.prefix"), prefix as i64);
        m.put(format!("{p}.plain"), &plain);
        m.put(format!("{p}.packet"), &packet);
        let receiver = if sender == 1 { 2 } else { 1 };
        let decrypted = calls
            .get_mut(&receiver)
            .unwrap()
            .decrypt(USER_BASE + sender as i64, channel, &packet, env.now)
            .unwrap();
        assert_eq!(decrypted, plain);
    }

    let mut messages = Vec::new();
    for _round in 0..2 {
        let mut outgoing = Vec::new();
        for i in 1..=3 {
            outgoing.extend(calls.get_mut(&i).unwrap().pull_outbound_messages().unwrap());
        }
        for msg in outgoing {
            for i in 1..=3 {
                calls
                    .get_mut(&i)
                    .unwrap()
                    .receive_inbound_message(&server(msg.clone()))
                    .unwrap();
            }
            messages.push(msg);
        }
    }
    for (k, msg) in messages.iter().enumerate() {
        m.put(format!("vrf.msg.{k}"), msg);
    }
    let state = calls[&1].get_verification_state().unwrap();
    for i in 1..=3 {
        assert_eq!(
            calls[&i].get_verification_state().unwrap().emoji_hash,
            state.emoji_hash
        );
    }
    let emoji_hash = state.emoji_hash.unwrap();
    m.put_int("vrf.height", state.height as i64);
    m.put("vrf.emoji_hash", &emoji_hash);
    m.put("vrf.emoji", emoji_string(&emoji_hash).as_bytes());
}

fn generate_rust_material() -> Material {
    let mut env = Env {
        rng: DeterministicRng::new(b"kitsulan-e2e-interop/rust-material"),
        now: Timestamp::from_millis(1_000_000),
    };
    let mut m = Material::new();
    gen_basic(&mut m, &mut env);
    for sc in &SCENARIOS {
        gen_call(&mut m, sc, &mut env);
    }
    m
}

// ------------------------------------------------------------------ проверка (как harness check)

fn check_basic(m: &Material, c: &mut Checks) {
    for i in 0..KEY_COUNT {
        let key = key_by_index(i);
        let pfx = format!("key.{i}");
        c.check(
            m.get(&format!("{pfx}.public")) == key.public_key().as_bytes(),
            format!("{pfx}.public"),
        );
        let message = m.get(&format!("{pfx}.message"));
        let signature = m.get(&format!("{pfx}.signature"));
        c.check(
            signature == key.sign(message).as_bytes(),
            format!("{pfx}.signature equal"),
        );
        c.check(
            key.public_key()
                .verify(message, &Signature::from_slice(signature).unwrap())
                .is_ok(),
            format!("{pfx}.signature verify"),
        );
        for j in 0..KEY_COUNT {
            let shared = key
                .compute_shared_secret(&key_by_index(j).public_key())
                .unwrap();
            c.check(
                m.get(&format!("shared.{i}.{j}")) == &shared[..],
                format!("shared.{i}.{j}"),
            );
        }
    }

    let key0 = key_by_index(0);
    for (k, raw) in raw_public_keys().iter().enumerate() {
        c.check(
            m.get(&format!("raw.{k}.public")) == raw,
            format!("raw.{k}.public"),
        );
        let expected = m.get(&format!("raw.{k}.shared"));
        let ok = match key0.compute_shared_secret(&PublicKey::from_bytes(*raw)) {
            Ok(shared) => expected == &shared[..],
            Err(_) => expected == b"error",
        };
        c.check(ok, format!("raw.{k}.shared"));
    }

    for (k, case) in message_cases().iter().enumerate() {
        let pfx = format!("msg.{k}");
        let secret = m.get(&format!("{pfx}.secret"));
        let data = m.get(&format!("{pfx}.data"));
        let extra = m.get(&format!("{pfx}.extra"));
        c.check(
            secret == case.secret && data == case.data && extra == case.extra,
            format!("{pfx} inputs"),
        );
        let encrypted = m.get(&format!("{pfx}.encrypted"));
        match decrypt_data(encrypted, secret, extra) {
            Ok(decrypted) => {
                c.check(&decrypted.data[..] == data, format!("{pfx} decrypt"));
                c.check(
                    m.get(&format!("{pfx}.large_msg_id")) == decrypted.large_msg_id,
                    format!("{pfx} large_msg_id"),
                );
            }
            Err(err) => c.check(false, format!("{pfx} decrypt: {err}")),
        }
        c.check(
            m.get(&format!("{pfx}.deterministic"))
                == encrypt_data_deterministic(data, secret, extra)
                    .unwrap()
                    .data,
            format!("{pfx} deterministic"),
        );
        let header = m.get(&format!("{pfx}.header"));
        let encrypted_header = m.get(&format!("{pfx}.encrypted_header"));
        c.check(
            encrypted_header == encrypt_header(header, encrypted, secret).unwrap(),
            format!("{pfx} encrypt_header"),
        );
        c.check(
            decrypt_header(encrypted_header, encrypted, secret)
                .map(|h| &h[..] == header)
                .unwrap_or(false),
            format!("{pfx} decrypt_header"),
        );
    }

    for k in 0..4 {
        let data = m.get(&format!("words.{k}.data"));
        c.check(
            m.get(&format!("words.{k}.words"))
                == generate_verification_words(data).join(" ").as_bytes(),
            format!("words.{k}"),
        );
        let emoji_hash = m.get(&format!("emoji.{k}.hash"));
        c.check(
            m.get(&format!("emoji.{k}.emoji")) == emoji_string(emoji_hash).as_bytes(),
            format!("emoji.{k}"),
        );
    }

    let mut chain = Blockchain::create_empty();
    for k in 0..12 {
        let name = format!("kv.block.{k}");
        let bytes = m.get(&name);
        let block = match Block::from_tl_serialized(bytes) {
            Ok(block) => block,
            Err(err) => {
                c.check(false, format!("{name} parse: {err}"));
                return;
            }
        };
        let own = chain
            .set_value(&kv_key(k), &kv_value(k), &key_by_index(k % 2))
            .unwrap();
        c.check(
            own.to_tl_serialized().unwrap() == bytes,
            format!("{name} bytes equal"),
        );
        let status = chain.try_apply_block(block, ValidateOptions::default());
        c.check(status.is_ok(), format!("{name} apply: {status:?}"));
        if k == 3 {
            let group_bytes = m.get("kv.group_block");
            let own = chain
                .build_block(kv_group_change(), &key_by_index(0))
                .unwrap();
            c.check(
                own.to_tl_serialized().unwrap() == group_bytes,
                "kv.group_block bytes equal",
            );
            let status = chain.try_apply_block(
                Block::from_tl_serialized(group_bytes).unwrap(),
                ValidateOptions::default(),
            );
            c.check(status.is_ok(), format!("kv.group_block apply: {status:?}"));
        }
    }
    c.check(
        m.get("kv.final_hash") == chain.state().key_value_state().get_hash(),
        "kv.final_hash",
    );
}

fn check_call(m: &Material, sc: &Scenario, c: &mut Checks, env: &mut Env) {
    let pfx = sc.prefix;
    let blocks: Vec<Vec<u8>> = (0..)
        .map(|h| format!("{pfx}.block.{h}"))
        .take_while(|name| m.has(name))
        .map(|name| m.get(&name).to_vec())
        .collect();
    c.check(blocks.len() == 4, format!("{pfx}: 4 blocks"));
    if blocks.len() != 4 {
        return;
    }

    // Сервер: полная проверка.
    let mut chain = Blockchain::create_empty();
    for (h, block) in blocks.iter().enumerate() {
        let status = Block::from_tl_serialized(&local(block))
            .and_then(|b| chain.try_apply_block(b, ValidateOptions::default()));
        c.check(
            status.is_ok(),
            format!("{pfx}.block server apply {h}: {status:?}"),
        );
    }

    // Участники.
    let mut calls: BTreeMap<usize, Call> = BTreeMap::new();
    for (h, block) in blocks.iter().enumerate() {
        for (i, call) in calls.iter_mut() {
            if call.get_status().is_err() {
                continue;
            }
            let status = call.apply_block(block, &mut env.rng, env.now);
            let removed = h == 3 && *i == 0;
            c.check(
                status.is_ok() != removed,
                format!("{pfx} apply block {h} user {i}"),
            );
        }
        calls.insert(h, make_call(sc, h, block, env));
        for (i, call) in &calls {
            if call.get_status().is_err() {
                continue;
            }
            let name = format!("{pfx}.shared_key.{h}.{}", USER_BASE + *i as i64);
            c.check(
                m.has(&name) && m.get(&name) == &call.shared_key().unwrap()[..],
                name,
            );
            c.check(
                m.get(&format!("{pfx}.words.{h}"))
                    == call
                        .get_verification_words()
                        .unwrap()
                        .words
                        .join(" ")
                        .as_bytes(),
                format!("{pfx}.words.{h} user {i}"),
            );
        }
    }

    if sc.version != 0 {
        return;
    }

    for k in (0..).take_while(|k| m.has(&format!("pkt.{k}.packet"))) {
        let p = format!("pkt.{k}");
        let sender = m.get_int(&format!("{p}.sender"));
        let channel = m.get_int(&format!("{p}.channel")) as i32;
        let prefix = m.get_int(&format!("{p}.prefix")) as usize;
        let packet = m.get(&format!("{p}.packet"));
        let plain = m.get(&format!("{p}.plain"));
        c.check(
            packet[..prefix] == plain[..prefix],
            format!("{p} clear prefix"),
        );
        for receiver in 1..=3usize {
            if USER_BASE + receiver as i64 == sender {
                continue;
            }
            let result = calls
                .get_mut(&receiver)
                .unwrap()
                .decrypt(sender, channel, packet, env.now);
            c.check(
                result.as_deref() == Ok(plain),
                format!("{p} decrypt by {receiver}: {:?}", result.err()),
            );
        }
    }

    let mut server_chain = CallVerificationChain::new();
    server_chain.on_new_main_block(&chain).unwrap();
    let messages: Vec<&[u8]> = (0..)
        .map(|k| format!("vrf.msg.{k}"))
        .take_while(|name| m.has(name))
        .map(|name| m.get(&name))
        .collect();
    c.check(messages.len() == 6, "vrf: 6 messages");
    for i in 1..=3 {
        calls.get_mut(&i).unwrap().pull_outbound_messages().unwrap();
    }
    for (k, msg) in messages.iter().enumerate() {
        let status = server_chain.try_apply_block(msg);
        c.check(status.is_ok(), format!("vrf.msg.{k} server: {status:?}"));
        for i in 1..=3 {
            let status = calls
                .get_mut(&i)
                .unwrap()
                .receive_inbound_message(&server(msg.to_vec()));
            c.check(
                status.is_ok(),
                format!("vrf.msg.{k} participant {i}: {status:?}"),
            );
        }
    }
    let expected = m.get("vrf.emoji_hash");
    let state = server_chain.get_verification_state();
    c.check(
        state.emoji_hash.as_deref() == Some(expected),
        "vrf.emoji_hash server",
    );
    c.check(state.height as i64 == m.get_int("vrf.height"), "vrf.height");
    for i in 1..=3 {
        let state = calls[&i].get_verification_state().unwrap();
        c.check(
            state.emoji_hash.as_deref() == Some(expected),
            format!("vrf.emoji_hash participant {i}"),
        );
    }
    c.check(
        m.get("vrf.emoji") == emoji_string(expected).as_bytes(),
        "vrf.emoji",
    );
}

fn check_material(m: &Material, what: &str) {
    let mut env = Env {
        rng: DeterministicRng::new(b"kitsulan-e2e-interop/check"),
        now: Timestamp::from_millis(2_000_000),
    };
    let mut checks = Checks::default();
    check_basic(m, &mut checks);
    for sc in &SCENARIOS {
        check_call(m, sc, &mut checks, &mut env);
    }
    checks.finish(what);
}

fn fixture_path(name: &str) -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

#[test]
fn cpp_material_is_accepted() {
    let text = std::fs::read_to_string(fixture_path("cpp_fixtures.txt")).unwrap();
    check_material(&Material::parse(&text), "C++ material");
}

#[test]
fn rust_material_matches_fixture() {
    let material = generate_rust_material();
    // Свой материал Rust принимает (то же, что потом проверяет C++).
    check_material(&material, "Rust material");
    let rendered = material
        .render("kitsulan-e2e interop: материал Rust (tests/interop.rs). Строки «имя hex».");
    let path = fixture_path("rust_material.txt");
    if std::env::var_os("E2E_BLESS").is_some() {
        std::fs::write(&path, &rendered).unwrap();
        return;
    }
    let committed = std::fs::read_to_string(&path).unwrap();
    assert!(
        committed == rendered,
        "rust_material.txt устарел: пересоздайте с E2E_BLESS=1 и проверьте в C++ (interop/README.md)"
    );
}
