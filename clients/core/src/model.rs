// SPDX-License-Identifier: AGPL-3.0-or-later
//! Модель ядра клиента (Ш5.3в, Р80, Р107): что клиент знает о потоках аккаунта и структуре
//! сообществ, и версии, до которых он их применил.
//!
//! - **`Sync`** несёт версии модели ([`Model::known`]); сервер отвечает разницей, ядро применяет её
//!   ([`Model::apply_synced`]) и отдаёт интерфейсу полный `Synced`, собранный из модели, — переводчик
//!   в события Fluxer видит то же, что при первом входе.
//! - **События** потоков применяются сразу ([`Model::apply_event`]). Версия аккаунта сдвигается по
//!   `StreamVersion` только подряд: пропуск номера — изменение ещё в пути, пришедшие позже версии
//!   придерживаются (Р87). Версия сообщества — по его `StreamVersion` (Р86).
//! - Поток, который модель могла применить неверно (событие о сообществе без структуры, сообщество
//!   без известной версии), помечается грязным: в следующем `Sync` его версия — 0, и он приходит
//!   целиком.
//!
//! Головы каналов и прочитанное `Synced` несёт всегда целиком — модель их не хранит.

use std::collections::{BTreeSet, HashSet};

use prost::Message;

use crate::proto::gateway::{self as gw, StreamKind, event};
use crate::proto::kitsulan::guild::v1::{Channel, Role};
use crate::proto::kitsulan::relationship::v1::Block;
use crate::store::{Batch, Store};

// Ключи хранилища: вид, затем id в big-endian — по порядку id.
const ACCOUNT: &[u8] = b"a/";
const SELF: &[u8] = b"a/self";
const SETTINGS: &[u8] = b"a/settings";
const NOTIFICATIONS: &[u8] = b"a/n/";
const BLOCKS: &[u8] = b"a/b/";
const DIRECT: &[u8] = b"a/d/";
const GUILDS: &[u8] = b"g/";
const USERS: &[u8] = b"u/";
/// Главная инстанса (Ш5.4а): `page.v1.Page` байтами — ядро её не разбирает.
const HOME: &[u8] = b"i/home";
/// Сообщество: версия, своё участие, счётчики (`GuildSync` без структуры).
const META: u8 = b'm';
/// Сообщество: структура (`GuildStructure`).
const STRUCTURE: u8 = b's';
/// Сообщество: лобби (Ш5.4в2, Р169) — `page.v1.Page` байтами, версия — в `META`.
const LOBBY: u8 = b'l';

fn key(prefix: &[u8], ids: &[u64]) -> Vec<u8> {
    let mut key = prefix.to_vec();
    for id in ids {
        key.extend_from_slice(&id.to_be_bytes());
    }
    key
}

fn guild_key(guild_id: u64, part: u8) -> Vec<u8> {
    let mut key = key(GUILDS, &[guild_id]);
    key.push(part);
    key
}

pub struct Model<S: Store> {
    store: S,
    self_id: u64,
    /// Версия аккаунта, до которой всё применено подряд.
    account_version: u64,
    /// Пришедшие версии аккаунта новее следующей — ждут пропущенную.
    held: BTreeSet<u64>,
    /// Версия аккаунта, отправленная в последнем `Sync`: 0 — ответ несёт все строки.
    sent_account_version: u64,
    /// Сообщества, чью структуру модель могла применить неверно: в `Sync` их нет.
    dirty_guilds: HashSet<u64>,
    /// Версия главной инстанса, страница которой лежит под `HOME`.
    instance_version: u64,
}

/// Что модель знает — для `Sync`.
pub struct Known {
    pub account_version: u64,
    pub guilds: Vec<gw::GuildVersion>,
    pub instance_version: u64,
}

impl<S: Store> Model<S> {
    pub fn new(store: S) -> Self {
        Self {
            store,
            self_id: 0,
            account_version: 0,
            held: BTreeSet::new(),
            sent_account_version: 0,
            dirty_guilds: HashSet::new(),
            instance_version: 0,
        }
    }

    /// Что модель уже знает — для `Sync`: версии аккаунта, структур сообществ и главной.
    pub fn known(&mut self) -> Known {
        self.sent_account_version = self.account_version;
        let guilds = self
            .guild_ids()
            .into_iter()
            .filter(|id| !self.dirty_guilds.contains(id))
            .filter_map(|id| {
                self.structure(id)?;
                let meta = self.meta(id)?;
                Some(gw::GuildVersion {
                    guild_id: id,
                    version: meta.version,
                    // Лобби нет в хранилище — пусть придёт целиком.
                    lobby_version: if self.lobby(id).is_some() {
                        meta.lobby_version
                    } else {
                        0
                    },
                })
            })
            .collect();
        Known {
            account_version: self.account_version,
            guilds,
            instance_version: self.instance_version,
        }
    }

    /// Ответ на `Sync`: применить разницу и собрать полный `Synced` для интерфейса.
    pub fn apply_synced(&mut self, synced: gw::Synced, visible: &HashSet<u64>) -> gw::Synced {
        let mut batch = Batch::default();

        // С нуля — строки аккаунта приходят все: прежние забыть.
        if self.sent_account_version == 0 {
            batch.delete_prefix(ACCOUNT.to_vec());
        }
        if let Some(user) = &synced.user {
            self.self_id = user.user_id;
            batch.put(SELF.to_vec(), user.encode_to_vec());
        }
        if let Some(settings) = &synced.user_settings {
            batch.put(SETTINGS.to_vec(), settings.clone());
        }
        for row in &synced.notification_settings {
            batch.put(
                key(NOTIFICATIONS, &[row.guild_id, row.channel_id]),
                row.encode_to_vec(),
            );
        }
        for block in &synced.blocks {
            let key = key(BLOCKS, &[block.user_id]);
            if block.blocked {
                batch.put(key, block.encode_to_vec());
            } else {
                batch.delete(key);
            }
        }
        // При синхронизации дельты закрытые на другом устройстве диалоги
        // отсутствуют в полном списке состояний каналов.
        if self.sent_account_version != 0 {
            for (stored, _) in self.store.scan(DIRECT) {
                let Ok(bytes) = stored[DIRECT.len()..].try_into() else {
                    continue;
                };
                if !visible.contains(&u64::from_be_bytes(bytes)) {
                    batch.delete(stored);
                }
            }
        }
        for channel in &synced.direct_channels {
            batch.put(key(DIRECT, &[channel.channel_id]), channel.encode_to_vec());
        }
        for user in &synced.users {
            batch.put(key(USERS, &[user.user_id]), user.encode_to_vec());
        }

        // Список сообществ — всегда целиком: чего в нём нет, того у человека больше нет.
        let current: HashSet<u64> = synced.guilds.iter().map(|g| g.guild_id).collect();
        for id in self.guild_ids() {
            if !current.contains(&id) {
                batch.delete_prefix(key(GUILDS, &[id]));
                self.dirty_guilds.remove(&id);
            }
        }
        for sync in &synced.guilds {
            let mut meta = sync.clone();
            // Лобби — своей версией (Р169): страница пришла, только если версия другая;
            // пустые байты — пустое лобби, версия 0 — лобби не настраивали.
            let lobby = std::mem::take(&mut meta.lobby);
            if self.meta(sync.guild_id).map(|m| m.lobby_version) != Some(sync.lobby_version)
                || self.lobby(sync.guild_id).is_none()
            {
                batch.put(guild_key(sync.guild_id, LOBBY), lobby);
            }
            match meta.structure.take() {
                Some(structure) => {
                    batch.put(
                        guild_key(sync.guild_id, STRUCTURE),
                        structure.encode_to_vec(),
                    );
                    self.dirty_guilds.remove(&sync.guild_id);
                }
                // Версия совпала, но структуры у модели нет — в следующий раз попросить целиком.
                None if self.structure(sync.guild_id).is_none() => {
                    self.dirty_guilds.insert(sync.guild_id);
                }
                None => {}
            }
            // Голос мимолётен (Р258): интерфейсу — из этого `Synced`, в базу — нет. Ветки (Р360) —
            // так же: сервер шлёт их всегда, версии у них нет.
            meta.voice_states.clear();
            meta.threads.clear();
            batch.put(guild_key(sync.guild_id, META), meta.encode_to_vec());
        }
        // Главную сервер шлёт, только если версия другая; пустые байты — пустая страница.
        if synced.instance_version != self.instance_version {
            batch.put(HOME.to_vec(), synced.home.clone());
            self.instance_version = synced.instance_version;
        }
        self.store.apply(batch);

        self.account_version = synced.account_version;
        self.held.clear();
        self.compose(synced)
    }

    /// Событие потока аккаунта или структуры сообщества — в модель. `now_ms` — когда пришло:
    /// время новой блокировки, которого событие не несёт.
    pub fn apply_event(&mut self, event: &gw::Event, now_ms: u64) {
        use event::Kind;
        let Some(kind) = &event.kind else { return };
        let mut batch = Batch::default();
        match kind {
            Kind::InstanceHomeUpdated(e) => {
                if e.version > self.instance_version {
                    batch.put(HOME.to_vec(), e.page.clone());
                    self.instance_version = e.version;
                }
            }
            Kind::UserSettingsUpdated(e) => {
                if let Some(settings) = &e.settings {
                    batch.put(SETTINGS.to_vec(), settings.clone());
                }
            }
            Kind::NotificationSettingsUpdated(e) => {
                if let Some(row) = &e.settings {
                    batch.put(
                        key(NOTIFICATIONS, &[row.guild_id, row.channel_id]),
                        row.encode_to_vec(),
                    );
                }
            }
            Kind::BlockUpdated(e) => {
                let key = key(BLOCKS, &[e.user_id]);
                if e.blocked {
                    let block = Block {
                        user_id: e.user_id,
                        updated_at_ms: i64::try_from(now_ms).unwrap_or(i64::MAX),
                        blocked: true,
                    };
                    batch.put(key, block.encode_to_vec());
                } else {
                    batch.delete(key);
                }
            }
            Kind::DirectChannelClosed(e) => {
                batch.delete(key(DIRECT, &[e.channel_id]));
            }
            Kind::DirectChannelCreated(e) => {
                if let Some(channel) = &e.channel {
                    batch.put(key(DIRECT, &[channel.channel_id]), channel.encode_to_vec());
                }
                if let Some(peer) = &e.peer {
                    batch.put(key(USERS, &[peer.user_id]), peer.encode_to_vec());
                }
            }
            Kind::DirectChannelUpdated(e) => {
                if let Some(channel) = &e.channel {
                    batch.put(key(DIRECT, &[channel.channel_id]), channel.encode_to_vec());
                }
            }
            Kind::UserUpdated(e) => {
                if let Some(user) = &e.user {
                    if user.user_id == self.self_id {
                        batch.put(SELF.to_vec(), user.encode_to_vec());
                    }
                    // Людей модель держит только тех, на кого ссылаются её строки.
                    let key = key(USERS, &[user.user_id]);
                    if self.store.get(&key).is_some() {
                        batch.put(key, user.encode_to_vec());
                    }
                }
            }
            Kind::MemberUpdated(e) => {
                if let Some(member) = e.member.as_ref().filter(|m| m.user_id == self.self_id) {
                    self.update_meta(&mut batch, member.guild_id, |meta| {
                        meta.self_member = Some(member.clone());
                    });
                }
            }
            Kind::GuildCountsUpdated(e) => self.update_meta(&mut batch, e.guild_id, |meta| {
                meta.member_count = e.member_count;
                meta.online_count = e.online_count;
            }),
            Kind::GuildCreated(e) => {
                if let Some(snapshot) = &e.snapshot {
                    self.put_snapshot(&mut batch, snapshot);
                }
            }
            Kind::GuildLobbyUpdated(e) => {
                if let Some(mut meta) = self.meta(e.guild_id)
                    && e.version > meta.lobby_version
                {
                    meta.lobby_version = e.version;
                    batch.put(guild_key(e.guild_id, LOBBY), e.page.clone());
                    batch.put(guild_key(e.guild_id, META), meta.encode_to_vec());
                }
            }
            Kind::GuildUpdated(e) => {
                if let Some(guild) = &e.guild {
                    self.update_structure(&mut batch, guild.guild_id, |structure| {
                        structure.guild = Some(guild.clone());
                    });
                }
            }
            Kind::GuildDeleted(e) if !e.unavailable => {
                batch.delete_prefix(key(GUILDS, &[e.guild_id]));
                self.dirty_guilds.remove(&e.guild_id);
            }
            Kind::ChannelCreated(gw::ChannelCreated {
                channel: Some(channel),
                ..
            })
            | Kind::ChannelUpdated(gw::ChannelUpdated {
                channel: Some(channel),
            }) => self.update_structure(&mut batch, channel.guild_id, |structure| {
                upsert(&mut structure.channels, channel.clone(), |c: &Channel| {
                    c.channel_id
                });
            }),
            Kind::ChannelDeleted(e) => self.update_structure(&mut batch, e.guild_id, |structure| {
                structure.channels.retain(|c| c.channel_id != e.channel_id);
            }),
            Kind::RoleCreated(gw::RoleCreated { role: Some(role) })
            | Kind::RoleUpdated(gw::RoleUpdated { role: Some(role) }) => {
                self.update_structure(&mut batch, role.guild_id, |structure| {
                    upsert(&mut structure.roles, role.clone(), |r: &Role| r.role_id);
                });
            }
            Kind::RoleDeleted(e) => self.update_structure(&mut batch, e.guild_id, |structure| {
                structure.roles.retain(|r| r.role_id != e.role_id);
            }),
            // Свои эмодзи и стикеры (Р292) — часть структуры: список целиком.
            Kind::GuildEmojisUpdated(e) => {
                self.update_structure(&mut batch, e.guild_id, |structure| {
                    structure.emojis = e.emojis.clone();
                })
            }
            Kind::GuildStickersUpdated(e) => {
                self.update_structure(&mut batch, e.guild_id, |structure| {
                    structure.stickers = e.stickers.clone();
                })
            }
            Kind::StreamVersion(version) => match StreamKind::try_from(version.kind) {
                Ok(StreamKind::Account) => self.advance_account(version.version),
                Ok(StreamKind::Guild) => self.update_meta(&mut batch, version.id, |meta| {
                    meta.version = version.version;
                }),
                _ => {}
            },
            _ => {}
        }
        self.store.apply(batch);
    }

    // --- Внутреннее ---

    /// Версия аккаунта — только подряд; пришедшие раньше пропущенной ждут её.
    fn advance_account(&mut self, version: u64) {
        if version <= self.account_version {
            return;
        }
        if version != self.account_version + 1 {
            self.held.insert(version);
            return;
        }
        self.account_version = version;
        while self.held.remove(&(self.account_version + 1)) {
            self.account_version += 1;
        }
    }

    /// Снимок сообщества (`GuildCreated`: вступил или изменились права) — его структура целиком.
    /// Версии снимок не несёт: у нового сообщества она неизвестна — пусть придёт целиком.
    fn put_snapshot(&mut self, batch: &mut Batch, snapshot: &gw::GuildSnapshot) {
        let Some(guild) = &snapshot.guild else { return };
        let id = guild.guild_id;
        let structure = gw::GuildStructure {
            guild: Some(guild.clone()),
            channels: snapshot.channels.clone(),
            roles: snapshot.roles.clone(),
            emojis: snapshot.emojis.clone(),
            stickers: snapshot.stickers.clone(),
        };
        batch.put(guild_key(id, STRUCTURE), structure.encode_to_vec());
        // Лобби снимок несёт целиком.
        batch.put(guild_key(id, LOBBY), snapshot.lobby.clone());
        let meta = match self.meta(id) {
            Some(mut meta) => {
                meta.self_member = snapshot.self_member.clone();
                meta.member_count = snapshot.member_count;
                meta.online_count = snapshot.online_count;
                meta.lobby_version = snapshot.lobby_version;
                meta
            }
            None => {
                self.dirty_guilds.insert(id);
                gw::GuildSync {
                    guild_id: id,
                    version: 0,
                    structure: None,
                    self_member: snapshot.self_member.clone(),
                    member_count: snapshot.member_count,
                    online_count: snapshot.online_count,
                    lobby_version: snapshot.lobby_version,
                    lobby: Vec::new(),
                    // Голос мимолётен (Р258), ветки приходят всегда (Р360): в базе их нет.
                    voice_states: Vec::new(),
                    threads: Vec::new(),
                }
            }
        };
        batch.put(guild_key(id, META), meta.encode_to_vec());
    }

    fn update_meta(
        &mut self,
        batch: &mut Batch,
        guild_id: u64,
        change: impl FnOnce(&mut gw::GuildSync),
    ) {
        if let Some(mut meta) = self.meta(guild_id) {
            change(&mut meta);
            batch.put(guild_key(guild_id, META), meta.encode_to_vec());
        }
    }

    /// Изменение структуры; структуры у модели нет — сообщество грязное, придёт целиком.
    fn update_structure(
        &mut self,
        batch: &mut Batch,
        guild_id: u64,
        change: impl FnOnce(&mut gw::GuildStructure),
    ) {
        match self.structure(guild_id) {
            Some(mut structure) => {
                change(&mut structure);
                batch.put(guild_key(guild_id, STRUCTURE), structure.encode_to_vec());
            }
            None => {
                self.dirty_guilds.insert(guild_id);
            }
        }
    }

    fn compose(&self, synced: gw::Synced) -> gw::Synced {
        gw::Synced {
            session_id: synced.session_id,
            user: self.decode(SELF),
            account_version: self.account_version,
            user_settings: self.store.get(SETTINGS),
            notification_settings: self.values(NOTIFICATIONS),
            blocks: self.values(BLOCKS),
            direct_channels: self.values(DIRECT),
            // Полный состав на каждой синхронизации, в том числе после исключения.
            direct_groups: synced.direct_groups,
            pinned_direct_ids: synced.pinned_direct_ids,
            friendships: synced.friendships,
            user_notes: synced.user_notes,
            guilds: synced
                .guilds
                .into_iter()
                .map(|mut sync| {
                    sync.structure = self.structure(sync.guild_id);
                    sync.lobby = self.lobby(sync.guild_id).unwrap_or_default();
                    sync
                })
                .collect(),
            // Визит не сохраняем как членство. При каждом входе его проверяет сервер.
            visit: synced.visit,
            channel_states: synced.channel_states,
            read_states: synced.read_states,
            users: self.values(USERS),
            instance_version: self.instance_version,
            home: self.store.get(HOME).unwrap_or_default(),
            // Вход с кодом из приложения (Ш5.5а): сервер шлёт его в каждом `Synced`, модели хранить
            // нечего.
            totp_enabled: synced.totp_enabled,
            passkey_mfa: synced.passkey_mfa,
            // Сборка веб-клиента на сервере (Р279) — тоже из каждого `Synced`.
            client_build: synced.client_build,
            // Билет на аватары и баннеры (Р22) — из каждого `Synced`, до первой отрисовки людей.
            profile_images: synced.profile_images,
            // Идущие звонки в личных каналах (Р283) — мимолётное, модели хранить нечего.
            direct_calls: synced.direct_calls,
            // Свои «о себе» и местоимения (Р293) — сервер шлёт их в каждом `Synced`.
            about: synced.about,
            // Беда на сервере (Р298) — администратору, в каждом `Synced`.
            instance_health: synced.instance_health,
            // Свои ключи доступа (Ш5.5) — сервер шлёт их в каждом `Synced`, модели хранить нечего.
            passkeys: synced.passkeys,
        }
    }

    fn guild_ids(&self) -> Vec<u64> {
        self.store
            .scan(GUILDS)
            .into_iter()
            .filter(|(key, _)| key.last() == Some(&META))
            .filter_map(|(key, _)| {
                let id = key.get(GUILDS.len()..GUILDS.len() + 8)?;
                Some(u64::from_be_bytes(id.try_into().ok()?))
            })
            .collect()
    }

    fn meta(&self, guild_id: u64) -> Option<gw::GuildSync> {
        self.decode(&guild_key(guild_id, META))
    }

    fn structure(&self, guild_id: u64) -> Option<gw::GuildStructure> {
        self.decode(&guild_key(guild_id, STRUCTURE))
    }

    /// Лобби байтами; `None` — у модели его нет.
    fn lobby(&self, guild_id: u64) -> Option<Vec<u8>> {
        self.store.get(&guild_key(guild_id, LOBBY))
    }

    fn decode<M: Message + Default>(&self, key: &[u8]) -> Option<M> {
        M::decode(self.store.get(key)?.as_slice()).ok()
    }

    fn values<M: Message + Default>(&self, prefix: &[u8]) -> Vec<M> {
        self.store
            .scan(prefix)
            .into_iter()
            .filter_map(|(_, value)| M::decode(value.as_slice()).ok())
            .collect()
    }
}

/// Заменить элемент с тем же id или добавить в конец.
fn upsert<T>(items: &mut Vec<T>, item: T, id: impl Fn(&T) -> u64) {
    let target = id(&item);
    match items.iter_mut().find(|existing| id(existing) == target) {
        Some(existing) => *existing = item,
        None => items.push(item),
    }
}
