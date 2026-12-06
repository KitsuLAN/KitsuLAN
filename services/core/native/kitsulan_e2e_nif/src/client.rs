// SPDX-License-Identifier: AGPL-3.0-or-later
//! Участник звонка для тестов ядра (`Kitsulan.Voice.E2E.Native.client_*`): клиентская сторона
//! крейта — ключ на звонок, блок входа, применение блоков, рассылки сверки и эмодзи. Ядро само ею
//! не пользуется: так тесты проверяют журнал звонка насквозь, как его увидят клиенты.
//!
//! Случайность — детерминированная, из зерна теста: это не настоящие ключи.

use std::sync::{Arc, Mutex, MutexGuard};

use kitsulan_e2e::{
    Call, DeterministicRng, GroupParticipant, GroupState, PrivateKey, Timestamp,
    from_local_to_server,
};
use rustler::types::atom::ok;
use rustler::{Atom, Binary, Env, NifResult, Resource, ResourceArc};

use crate::binary;

// Права участника и не-участников — «добавлять и убирать».
const PERMISSIONS: i32 = 3;

pub struct TestClient(Mutex<State>);

struct State {
    user_id: i64,
    key: PrivateKey,
    /// `false` — клиент до Р366: участник версии 1 без ключа ML-KEM.
    post_quantum: bool,
    rng: DeterministicRng,
    call: Option<Call>,
    clock: u64,
}

#[rustler::resource_impl]
impl Resource for TestClient {}

impl TestClient {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

impl State {
    /// Как у клиентов KitsuLAN (Р366): постквантовый, версии 2, с ключом ML-KEM; `user_id` —
    /// под чьим именем (связку ключа ML-KEM подписывает свой ключ и на чужое имя).
    fn participant(&self, user_id: i64) -> GroupParticipant {
        if self.post_quantum {
            GroupParticipant::post_quantum(user_id, PERMISSIONS, &self.key)
        } else {
            GroupParticipant::new(user_id, PERMISSIONS, self.key.public_key())
        }
    }

    fn now(&mut self) -> Timestamp {
        self.clock += 1;
        Timestamp::from_millis(self.clock)
    }

    fn call(&mut self) -> Result<&mut Call, String> {
        self.call.as_mut().ok_or_else(|| "no call".to_string())
    }
}

type Result<T, E = String> = std::result::Result<T, E>;

fn text(err: kitsulan_e2e::Error) -> String {
    err.to_string()
}

/// `:ok` или `{:error, текст}`.
fn done(result: Result<()>) -> NifResult<Atom> {
    result
        .map(|()| ok())
        .map_err(|err| rustler::Error::Term(Box::new(err)))
}

/// Новый участник `user_id`; ключ — из зерна `seed`.
#[rustler::nif]
fn client_new(user_id: i64, seed: Binary) -> ResourceArc<TestClient> {
    new_client(user_id, seed.as_slice(), true)
}

/// Участник клиента до Р366: версия 1, ключа ML-KEM нет — ядро его в звонок не пускает.
#[rustler::nif]
fn client_new_classical(user_id: i64, seed: Binary) -> ResourceArc<TestClient> {
    new_client(user_id, seed.as_slice(), false)
}

fn new_client(user_id: i64, seed: &[u8], post_quantum: bool) -> ResourceArc<TestClient> {
    let mut rng = DeterministicRng::new(seed);
    let key = PrivateKey::generate(&mut rng);
    ResourceArc::new(TestClient(Mutex::new(State {
        user_id,
        key,
        post_quantum,
        rng,
        call: None,
        clock: 0,
    })))
}

/// Блок входа (локальный формат): нулевой, если `last` — `nil`, иначе «вхожу сам» поверх
/// последнего блока (серверный формат). `as_user` — чьим именем назваться (для проверок отказа);
/// `nil` — своим.
#[rustler::nif]
fn client_join_block<'a>(
    env: Env<'a>,
    client: ResourceArc<TestClient>,
    last: Option<Binary>,
    as_user: Option<i64>,
) -> Result<Binary<'a>> {
    let mut state = client.lock();
    let participant = state.participant(as_user.unwrap_or(state.user_id));
    let key = state.key.clone();
    let block = match last {
        None => {
            let group = GroupState {
                participants: vec![participant],
                external_permissions: PERMISSIONS,
            };
            Call::create_zero_block(&key, Arc::new(group), &mut state.rng)
        }
        Some(last) => {
            Call::create_self_add_block(&key, last.as_slice(), &participant, &mut state.rng)
        }
    }
    .map_err(text)?;
    Ok(binary(env, &block))
}

/// Звонок с блока, которым участник вошёл (серверный формат).
#[rustler::nif]
fn client_start(client: ResourceArc<TestClient>, block: Binary) -> NifResult<Atom> {
    let mut state = client.lock();
    let now = state.now();
    let (user_id, key) = (state.user_id, state.key.clone());
    done(
        Call::create(user_id, key, block.as_slice(), &mut state.rng, now)
            .map(|call| state.call = Some(call))
            .map_err(text),
    )
}

/// Блок журнала от ядра (серверный формат).
#[rustler::nif]
fn client_apply(client: ResourceArc<TestClient>, block: Binary) -> NifResult<Atom> {
    let mut state = client.lock();
    let now = state.now();
    let State { call, rng, .. } = &mut *state;
    done(match call.as_mut() {
        Some(call) => call.apply_block(block.as_slice(), rng, now).map_err(text),
        None => Err("no call".to_string()),
    })
}

/// Блок уборки (локальный формат): состав без `user_ids`, новый общий ключ.
#[rustler::nif]
fn client_remove_block<'a>(
    env: Env<'a>,
    client: ResourceArc<TestClient>,
    user_ids: Vec<i64>,
) -> Result<Binary<'a>> {
    let mut state = client.lock();
    let State { call, rng, .. } = &mut *state;
    let call = call.as_mut().ok_or_else(|| "no call".to_string())?;
    let current = call.get_group_state().map_err(text)?;
    let group = GroupState {
        participants: current
            .participants
            .iter()
            .filter(|p| !user_ids.contains(&p.user_id))
            .cloned()
            .collect(),
        external_permissions: current.external_permissions,
    };
    let block = call
        .build_change_state(Arc::new(group), rng)
        .map_err(text)?;
    Ok(binary(env, &block))
}

/// Рассылки сверки, которые участник должен отправить (локальный формат).
#[rustler::nif]
fn client_outbound<'a>(env: Env<'a>, client: ResourceArc<TestClient>) -> Result<Vec<Binary<'a>>> {
    let mut state = client.lock();
    let messages = state.call()?.pull_outbound_messages().map_err(text)?;
    Ok(messages.iter().map(|m| binary(env, m)).collect())
}

/// Рассылка сверки от ядра (серверный формат).
#[rustler::nif]
fn client_receive(client: ResourceArc<TestClient>, message: Binary) -> NifResult<Atom> {
    let mut state = client.lock();
    done(state.call().and_then(|call| {
        call.receive_inbound_message(message.as_slice())
            .map(|_| ())
            .map_err(text)
    }))
}

/// Четыре эмодзи сверки; `nil` — сверка ещё идёт.
#[rustler::nif]
fn client_emoji(client: ResourceArc<TestClient>) -> Result<Option<Vec<String>>> {
    let mut state = client.lock();
    let verification = state.call()?.get_verification_state().map_err(text)?;
    Ok(verification
        .emoji_fingerprints()
        .map(|emoji| emoji.iter().map(|e| e.to_string()).collect()))
}

/// Высота журнала у участника и SHA-256 общего ключа: тесты сравнивают ключи участников, не вынося
/// сам ключ.
#[rustler::nif]
fn client_state<'a>(env: Env<'a>, client: ResourceArc<TestClient>) -> Result<(i32, Binary<'a>)> {
    let mut state = client.lock();
    let call = state.call()?;
    let height = call.get_height().map_err(text)?;
    let key = call.shared_key().map_err(text)?;
    let digest = kitsulan_e2e::crypto::sha256(&key);
    Ok((height, binary(env, &digest)))
}

/// Перевести свой блок или рассылку в серверный формат (как их раздаёт ядро).
#[rustler::nif]
fn client_to_server<'a>(env: Env<'a>, bytes: Binary) -> Result<Binary<'a>> {
    let server = from_local_to_server(bytes.as_slice().to_vec()).map_err(text)?;
    Ok(binary(env, &server))
}
