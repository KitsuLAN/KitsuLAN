// SPDX-License-Identifier: AGPL-3.0-or-later
//! NIF журнала зашифрованного звонка (Ш7д, Р325) — `Kitsulan.Voice.E2E.Native`.
//!
//! Журнал — `ServerBlockchain` крейта `kitsulan-e2e`: блоки и рассылки сверки проверяются так же,
//! как у клиентов. Журнал живёт в процессе места голоса (Р326).
//!
//! Блок постквантового звонка (Р366) — до 512 КиБ: у звонка на 200 участников проверка входа или
//! уборки — около 1,5 мс, подложного блока предельного размера — несколько мс, выдача 32 блоков —
//! копия до 16 МиБ. Обычной функции NIF положено укладываться в 1 мс, поэтому проверка, запись и
//! выдача блоков — на «грязном» планировщике (`DirtyCpu`); рассылки сверки (~200 байт) — на обычном.
//!
//! Ошибки — `{:error, {причина, текст}}`: `:stale` — блок не поверх последнего (журнал ушёл
//! вперёд), `:invalid` — остальное.
//!
//! `client_*` (модуль `client`) — участник звонка для тестов ядра.

#![forbid(unsafe_code)]

use std::sync::{Mutex, MutexGuard};

use kitsulan_e2e::{BlockInfo, Error as E2eError, ErrorCode, GroupParticipant, ServerBlockchain};
use rustler::{Atom, Binary, Env, NifMap, NifTuple, OwnedBinary, Resource, ResourceArc};

mod client;

mod atoms {
    rustler::atoms! { stale, invalid }
}

/// Журнал звонка.
pub struct Chain(Mutex<ServerBlockchain>);

#[rustler::resource_impl]
impl Resource for Chain {}

impl Chain {
    fn lock(&self) -> MutexGuard<'_, ServerBlockchain> {
        // Паники внутри крейта нет (`forbid(unsafe_code)`, ошибки — значения); отравленный замок
        // всё равно держит целое состояние: изменения применяются только после всех проверок.
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

type NifResult<T> = Result<T, (Atom, String)>;

fn reason(err: E2eError) -> (Atom, String) {
    let atom = match err.code() {
        ErrorCode::InvalidBlockHeightMismatch | ErrorCode::InvalidBlockHashMismatch => {
            atoms::stale()
        }
        _ => atoms::invalid(),
    };
    (atom, err.to_string())
}

fn binary<'a>(env: Env<'a>, data: &[u8]) -> Binary<'a> {
    let mut owned = OwnedBinary::new(data.len()).expect("binary allocation");
    owned.as_mut_slice().copy_from_slice(data);
    owned.release(env)
}

/// Участник: `{user_id, флаги, открытый ключ, версия}`.
#[derive(NifTuple)]
struct Participant<'a> {
    user_id: i64,
    flags: i32,
    public_key: Binary<'a>,
    version: i32,
}

/// Что делает блок.
#[derive(NifMap)]
struct Info<'a> {
    height: i32,
    signer: Binary<'a>,
    participants: Vec<Participant<'a>>,
    external_permissions: i32,
}

fn participant<'a>(env: Env<'a>, p: &GroupParticipant) -> Participant<'a> {
    Participant {
        user_id: p.user_id,
        flags: p.flags,
        public_key: binary(env, p.public_key.as_bytes()),
        version: p.version,
    }
}

fn info<'a>(env: Env<'a>, info: &BlockInfo) -> Info<'a> {
    Info {
        height: info.height,
        signer: binary(env, info.signer.as_bytes()),
        participants: info
            .group_state
            .participants
            .iter()
            .map(|p| participant(env, p))
            .collect(),
        external_permissions: info.group_state.external_permissions,
    }
}

/// Новый журнал; держит `keep_blocks` последних блоков.
#[rustler::nif]
fn new(keep_blocks: usize) -> ResourceArc<Chain> {
    ResourceArc::new(Chain(Mutex::new(ServerBlockchain::with_history(
        keep_blocks,
    ))))
}

/// Проверить блок участника (локальный формат) без записи.
#[rustler::nif(schedule = "DirtyCpu")]
fn check_block<'a>(env: Env<'a>, chain: ResourceArc<Chain>, block: Binary) -> NifResult<Info<'a>> {
    let blockchain = chain.lock();
    blockchain
        .check_block(block.as_slice())
        .map(|i| info(env, &i))
        .map_err(reason)
}

/// Записать блок участника: `{сведения, блок в серверном формате}`.
#[rustler::nif(schedule = "DirtyCpu")]
fn apply_block<'a>(
    env: Env<'a>,
    chain: ResourceArc<Chain>,
    block: Binary,
) -> NifResult<(Info<'a>, Binary<'a>)> {
    let mut blockchain = chain.lock();
    let applied = blockchain
        .try_apply_block(block.as_slice())
        .map_err(reason)?;
    let server_block = blockchain
        .get_block(applied.height as usize, 0)
        .map_err(reason)?;
    Ok((info(env, &applied), binary(env, &server_block)))
}

/// Рассылка сверки участника `user_id`: `{номер, рассылка в серверном формате}` или `nil` —
/// рассылка для прошлого блока, уже не нужна.
#[rustler::nif]
fn apply_broadcast<'a>(
    env: Env<'a>,
    chain: ResourceArc<Chain>,
    user_id: i64,
    broadcast: Binary,
) -> NifResult<Option<(i64, Binary<'a>)>> {
    let mut blockchain = chain.lock();
    if !blockchain
        .try_apply_broadcast_from(user_id, broadcast.as_slice())
        .map_err(reason)?
    {
        return Ok(None);
    }
    let number = blockchain.next_broadcast() - 1;
    let server = blockchain.get_block(number as usize, 1).map_err(reason)?;
    Ok(Some((number, binary(env, &server))))
}

/// Блоки с высоты `from` (серверный формат): `{высота первого, блоки}`.
#[rustler::nif(schedule = "DirtyCpu")]
fn blocks<'a>(env: Env<'a>, chain: ResourceArc<Chain>, from: i64) -> (i64, Vec<Binary<'a>>) {
    let (first, items) = chain.lock().blocks_from(from);
    (first, items.iter().map(|b| binary(env, b)).collect())
}

/// Рассылки с номера `from` (серверный формат): `{номер первой, рассылки}`.
#[rustler::nif]
fn broadcasts<'a>(env: Env<'a>, chain: ResourceArc<Chain>, from: i64) -> (i64, Vec<Binary<'a>>) {
    let (first, items) = chain.lock().broadcasts_from(from);
    (first, items.iter().map(|b| binary(env, b)).collect())
}

/// `{высота последнего блока (-1 — журнала нет), номер следующей рассылки}`.
#[rustler::nif]
fn heights(chain: ResourceArc<Chain>) -> (i64, i64) {
    let blockchain = chain.lock();
    (blockchain.get_height().height, blockchain.next_broadcast())
}

rustler::init!("Elixir.Kitsulan.Voice.E2E.Native");
