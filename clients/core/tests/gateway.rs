// SPDX-License-Identifier: AGPL-3.0-or-later
//! Шлюз без сети: кадры сервера и таймеры подаются руками, проверяются выходы
//! (`docs/contracts/transport.md`, § 2).

use kitsulan_client_core::channels::Fetch;
use kitsulan_client_core::gateway::{Config, Event, Gateway, Input, Output, State, Timer};
use kitsulan_client_core::proto::common::ClientInfo;
use kitsulan_client_core::proto::gateway::{
    self as gw, ClientFrame, ServerFrame, client_frame, event, server_frame,
};
use kitsulan_client_core::proto::message::{
    self as msg, ChannelChanges, ChannelState, GetChannelChangesResponse,
    get_channel_changes_response,
};
use prost::Message as _;

const HEARTBEAT_MS: u64 = 30_000;

fn gateway() -> Gateway {
    Gateway::new(Config {
        token: "token".into(),
        client: ClientInfo {
            kind: 1,
            version: "0.1.0".into(),
        },
        status: gw::PresenceStatus::Online as i32,
        seed: 42,
    })
}

fn frame(seq: u64, kind: server_frame::Kind) -> Vec<u8> {
    ServerFrame {
        seq,
        kind: Some(kind),
    }
    .encode_to_vec()
}

fn hello() -> Vec<u8> {
    frame(
        0,
        server_frame::Kind::Hello(gw::Hello {
            min_protocol_version: 1,
            max_protocol_version: 1,
            heartbeat_interval_ms: HEARTBEAT_MS as u32,
            ..Default::default()
        }),
    )
}

fn synced(seq: u64, states: Vec<ChannelState>) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Synced(gw::Synced {
            session_id: b"session".to_vec(),
            channel_states: states,
            ..Default::default()
        }),
    )
}

fn message_created(seq: u64, channel_id: u64, pts: u64) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::MessageCreated(gw::MessageCreated {
                message: Some(msg::Message {
                    guild_id: 1,
                    channel_id,
                    message_id: pts,
                    ..Default::default()
                }),
                pts,
                ..Default::default()
            })),
        }),
    )
}

fn sent(outputs: &[Output]) -> Vec<client_frame::Kind> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Output::Send(bytes) => ClientFrame::decode(bytes.as_slice())
                .ok()
                .and_then(|f| f.kind),
            _ => None,
        })
        .collect()
}

fn emitted_frames(outputs: &[Output]) -> Vec<Vec<u8>> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Output::Emit(Event::Frame(bytes)) => Some(bytes.clone()),
            _ => None,
        })
        .collect()
}

fn reconnect_delay(outputs: &[Output]) -> Option<u64> {
    outputs.iter().find_map(|o| match o {
        Output::SetTimer {
            timer: Timer::Reconnect,
            after_ms,
        } => Some(*after_ms),
        _ => None,
    })
}

/// Подключиться и получить `Synced` с данными каналами; возвращает время.
fn connect(g: &mut Gateway, states: Vec<ChannelState>) -> u64 {
    assert_eq!(
        g.handle(0, Input::Start),
        vec![
            Output::Emit(Event::State(State::Connecting)),
            Output::Open,
            Output::SetTimer {
                timer: Timer::Open,
                after_ms: 15_000
            }
        ]
    );
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    g.handle(20, Input::Frame(synced(1, states)));
    20
}

#[test]
fn handshake_identifies_then_reports_connected() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    assert_eq!(
        g.handle(0, Input::Opened),
        vec![
            Output::CancelTimer(Timer::Open),
            Output::SetTimer {
                timer: Timer::Hello,
                after_ms: 15_000
            }
        ]
    );
    let out = g.handle(10, Input::Frame(hello()));
    assert!(out.contains(&Output::CancelTimer(Timer::Hello)));
    // Первый пульс — в случайный момент интервала (Ш-2).
    assert!(out.iter().any(|o| matches!(
        o,
        Output::SetTimer { timer: Timer::Heartbeat, after_ms } if (1..=HEARTBEAT_MS).contains(after_ms)
    )));
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => {
            assert_eq!(sync.token, "token");
            assert_eq!(sync.protocol_version, 1);
        }
        other => panic!("ждали Sync, пришло {other:?}"),
    }
    let out = g.handle(20, Input::Frame(synced(0, vec![])));
    assert_eq!(out[0], Output::Emit(Event::State(State::Connected)));
    // Интерфейсу — `Synced`, собранный из модели (Ш5.3в).
    match &out[1..] {
        [Output::Emit(Event::Frame(bytes))] => {
            let frame = ServerFrame::decode(bytes.as_slice()).expect("кадр");
            assert!(matches!(
                frame.kind,
                Some(server_frame::Kind::Synced(ref s)) if s.session_id == b"session"
            ));
        }
        other => panic!("ждали один кадр Synced, пришло {other:?}"),
    }
}

// --- Модель и версии потоков (Ш5.3в) ---

const GUILD: u64 = 7;

fn structure(channels: &[(u64, &str)]) -> gw::GuildStructure {
    use kitsulan_client_core::proto::kitsulan::guild::v1::{Channel, Guild};
    gw::GuildStructure {
        guild: Some(Guild {
            guild_id: GUILD,
            name: "нора".into(),
            ..Default::default()
        }),
        channels: channels
            .iter()
            .map(|(id, name)| Channel {
                channel_id: *id,
                guild_id: GUILD,
                name: (*name).into(),
                ..Default::default()
            })
            .collect(),
        roles: vec![],
        emojis: vec![],
        stickers: vec![],
    }
}

fn synced_with(
    account_version: u64,
    guild_version: u64,
    with: Option<gw::GuildStructure>,
) -> Vec<u8> {
    frame(
        0,
        server_frame::Kind::Synced(gw::Synced {
            session_id: b"session".to_vec(),
            account_version,
            guilds: vec![gw::GuildSync {
                guild_id: GUILD,
                version: guild_version,
                structure: with,
                ..Default::default()
            }],
            ..Default::default()
        }),
    )
}

fn resync(g: &mut Gateway, at: u64) -> Vec<Output> {
    g.handle(at, Input::Closed { code: 1006 });
    g.handle(at + 10, Input::Timer(Timer::Reconnect));
    g.handle(at + 10, Input::Opened);
    g.handle(at + 20, Input::Frame(hello()));
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            ..Default::default()
        }),
    );
    g.handle(at + 30, Input::Frame(invalid))
}

fn emitted_synced(out: &[Output]) -> gw::Synced {
    out.iter()
        .find_map(|o| match o {
            Output::Emit(Event::Frame(bytes)) => {
                match ServerFrame::decode(bytes.as_slice()).ok()?.kind {
                    Some(server_frame::Kind::Synced(synced)) => Some(synced),
                    _ => None,
                }
            }
            _ => None,
        })
        .expect("Synced для интерфейса")
}

fn stream_version(seq: u64, kind: gw::StreamKind, id: u64, version: u64) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::StreamVersion(gw::StreamVersion {
                kind: kind as i32,
                id,
                version,
            })),
        }),
    )
}

#[test]
fn resync_sends_model_versions_and_gets_a_full_snapshot_from_a_difference() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    g.handle(
        20,
        Input::Frame(synced_with(5, 3, Some(structure(&[(70, "общий")])))),
    );

    // После обрыва и истёкшей сессии — Sync с версиями модели, а не с нулями.
    let out = resync(&mut g, 100);
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => {
            assert_eq!(sync.account_version, 5);
            assert_eq!(
                sync.guilds,
                vec![gw::GuildVersion {
                    guild_id: GUILD,
                    version: 3,
                    lobby_version: 0
                }]
            );
        }
        other => panic!("ждали Sync, пришло {other:?}"),
    }

    // Разница без структуры — интерфейс всё равно получает структуру из модели.
    let out = g.handle(140, Input::Frame(synced_with(5, 3, None)));
    let full = emitted_synced(&out);
    let channels = &full.guilds[0]
        .structure
        .as_ref()
        .expect("структура из модели")
        .channels;
    assert_eq!(channels[0].name, "общий");
}

#[test]
fn settings_preserve_unknown_bytes_and_distinguish_empty_from_missing() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let snapshot = |user_settings| {
        frame(
            0,
            server_frame::Kind::Synced(gw::Synced {
                session_id: b"session".to_vec(),
                account_version: 1,
                user_settings,
                ..Default::default()
            }),
        )
    };
    let raw = vec![0xf0, 0x01, 0, 0x80, 0x7d, 1];
    let first = emitted_synced(&g.handle(20, Input::Frame(snapshot(Some(raw.clone())))));
    assert_eq!(first.user_settings, Some(raw.clone()));
    resync(&mut g, 100);
    let next = emitted_synced(&g.handle(140, Input::Frame(snapshot(None))));
    assert_eq!(next.user_settings, Some(raw));
    resync(&mut g, 200);
    let clear = emitted_synced(&g.handle(240, Input::Frame(snapshot(Some(vec![])))));
    assert_eq!(clear.user_settings, Some(vec![]));
}

#[test]
fn sync_prunes_closed_dialogs_but_keeps_unchanged_ones() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let snapshot = |ids: &[u64], full: bool| {
        frame(
            0,
            server_frame::Kind::Synced(gw::Synced {
                session_id: b"session".to_vec(),
                account_version: if full { 5 } else { 6 },
                direct_channels: ids
                    .iter()
                    .filter(|_| full)
                    .map(|&channel_id| {
                        kitsulan_client_core::proto::kitsulan::direct::v1::DirectChannel {
                            channel_id,
                            ..Default::default()
                        }
                    })
                    .collect(),
                channel_states: ids
                    .iter()
                    .map(|&channel_id| ChannelState {
                        channel_id,
                        ..Default::default()
                    })
                    .collect(),
                ..Default::default()
            }),
        )
    };
    let first = emitted_synced(&g.handle(20, Input::Frame(snapshot(&[50, 60], true))));
    assert_eq!(first.direct_channels.len(), 2);
    resync(&mut g, 100);
    let next = emitted_synced(&g.handle(140, Input::Frame(snapshot(&[60], false))));
    assert_eq!(next.direct_channels.len(), 1);
    assert_eq!(next.direct_channels[0].channel_id, 60);
}

#[test]
fn direct_groups_do_not_survive_removal_on_resync() {
    use kitsulan_client_core::proto::kitsulan::direct::v1::DirectGroup;
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let snapshot = |direct_groups| {
        frame(
            0,
            server_frame::Kind::Synced(gw::Synced {
                session_id: b"session".to_vec(),
                direct_groups,
                ..Default::default()
            }),
        )
    };
    let group = DirectGroup {
        channel_id: 42,
        owner_id: 7,
        full_history: true,
        ..Default::default()
    };
    let group = group.encode_to_vec();
    let first = emitted_synced(&g.handle(20, Input::Frame(snapshot(vec![group.clone()]))));
    assert_eq!(first.direct_groups, [group]);
    resync(&mut g, 100);
    let next = emitted_synced(&g.handle(140, Input::Frame(snapshot(vec![]))));
    assert!(next.direct_groups.is_empty());
}

#[test]
fn direct_pins_keep_server_order_and_clear_on_resync() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let snapshot = |pins| {
        frame(
            0,
            server_frame::Kind::Synced(gw::Synced {
                session_id: b"session".to_vec(),
                pinned_direct_ids: pins,
                ..Default::default()
            }),
        )
    };
    let first = emitted_synced(&g.handle(20, Input::Frame(snapshot(vec![90, 50]))));
    assert_eq!(first.pinned_direct_ids, [90, 50]);
    resync(&mut g, 100);
    let next = emitted_synced(&g.handle(140, Input::Frame(snapshot(vec![]))));
    assert!(next.pinned_direct_ids.is_empty());
}

/// Мимолётное из `Synced` — флаг кода из приложения (Ш5.5а), ключи доступа (Ш5.5), сборка клиента,
/// билет на картинки, звонки в личных (Р283): полный `Synced` интерфейсу несёт их из присланного.
#[test]
fn synced_passes_totp_flag_to_the_interface() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let synced = frame(
        0,
        server_frame::Kind::Synced(gw::Synced {
            session_id: b"session".to_vec(),
            totp_enabled: true,
            passkey_mfa: true,
            passkeys: vec![
                kitsulan_client_core::proto::kitsulan::identity::v1::Credential {
                    credential_id: 9,
                    label: "Телефон".to_string(),
                    ..Default::default()
                },
            ],
            client_build: "abc123.1".to_string(),
            profile_images: Some(
                kitsulan_client_core::proto::kitsulan::identity::v1::ProfileImagesTicket {
                    blob_url: "http://files/v1/ns/kitsulan:instance/blob".to_string(),
                    passport: "p".to_string(),
                    expires_at_ms: 1,
                },
            ),
            direct_calls: vec![gw::DirectCall {
                channel_id: 7,
                ringing: vec![2],
                ..Default::default()
            }],
            ..Default::default()
        }),
    );
    let full = emitted_synced(&g.handle(20, Input::Frame(synced)));
    assert!(full.totp_enabled);
    assert!(full.passkey_mfa);
    assert_eq!(full.passkeys.len(), 1);
    assert_eq!(full.passkeys[0].label, "Телефон");
    assert_eq!(full.client_build, "abc123.1");
    assert_eq!(
        full.profile_images.map(|t| t.passport).as_deref(),
        Some("p")
    );
    assert_eq!(full.direct_calls.len(), 1);
    assert_eq!(full.direct_calls[0].ringing, vec![2]);
}

/// Главная инстанса (Ш5.4а): ядро хранит страницу байтами и отдаёт как есть.
#[test]
fn instance_home_is_kept_by_version_and_updated_by_event() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let page = b"page-v1".to_vec();
    let first = frame(
        0,
        server_frame::Kind::Synced(gw::Synced {
            session_id: b"session".to_vec(),
            instance_version: 1,
            home: page.clone(),
            ..Default::default()
        }),
    );
    assert_eq!(
        emitted_synced(&g.handle(20, Input::Frame(first))).home,
        page
    );

    // Событие правки — новая страница и версия.
    let updated = frame(
        1,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::InstanceHomeUpdated(gw::InstanceHomeUpdated {
                version: 2,
                page: b"page-v2".to_vec(),
            })),
        }),
    );
    g.handle(30, Input::Frame(updated));

    // После обрыва — Sync с версией главной; та же версия — страница из модели.
    let out = resync(&mut g, 100);
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => assert_eq!(sync.instance_version, 2),
        other => panic!("ждали Sync, пришло {other:?}"),
    }
    let same = frame(
        0,
        server_frame::Kind::Synced(gw::Synced {
            session_id: b"session".to_vec(),
            instance_version: 2,
            ..Default::default()
        }),
    );
    let full = emitted_synced(&g.handle(140, Input::Frame(same)));
    assert_eq!((full.instance_version, full.home), (2, b"page-v2".to_vec()));
}

/// Лобби сообщества (Ш5.4в2, Р169): своя версия рядом со структурой — в `Sync`, страница из
/// модели, правка событием.
#[test]
fn guild_lobby_is_kept_by_version_and_updated_by_event() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let lobby_synced = |lobby_version: u64, lobby: &[u8]| {
        frame(
            0,
            server_frame::Kind::Synced(gw::Synced {
                session_id: b"session".to_vec(),
                account_version: 5,
                guilds: vec![gw::GuildSync {
                    guild_id: GUILD,
                    version: 3,
                    structure: Some(structure(&[(70, "общий")])),
                    lobby_version,
                    lobby: lobby.to_vec(),
                    ..Default::default()
                }],
                ..Default::default()
            }),
        )
    };
    let full = emitted_synced(&g.handle(20, Input::Frame(lobby_synced(1, b"lobby-v1"))));
    assert_eq!(full.guilds[0].lobby, b"lobby-v1".to_vec());

    let updated = frame(
        1,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::GuildLobbyUpdated(gw::GuildLobbyUpdated {
                guild_id: GUILD,
                version: 2,
                page: b"lobby-v2".to_vec(),
            })),
        }),
    );
    g.handle(30, Input::Frame(updated));

    // После обрыва — Sync с версией лобби; та же версия — страница из модели.
    let out = resync(&mut g, 100);
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => {
            assert_eq!(
                (sync.guilds[0].version, sync.guilds[0].lobby_version),
                (3, 2)
            );
        }
        other => panic!("ждали Sync, пришло {other:?}"),
    }
    let mut same = gw::Synced {
        session_id: b"session".to_vec(),
        account_version: 5,
        guilds: vec![gw::GuildSync {
            guild_id: GUILD,
            version: 3,
            lobby_version: 2,
            ..Default::default()
        }],
        ..Default::default()
    };
    let full = emitted_synced(&g.handle(
        140,
        Input::Frame(frame(0, server_frame::Kind::Synced(same.clone()))),
    ));
    assert_eq!(
        (full.guilds[0].lobby_version, full.guilds[0].lobby.clone()),
        (2, b"lobby-v2".to_vec())
    );

    // Старое событие лобби не откатывает новое.
    let stale = frame(
        2,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::GuildLobbyUpdated(gw::GuildLobbyUpdated {
                guild_id: GUILD,
                version: 1,
                page: b"lobby-v1".to_vec(),
            })),
        }),
    );
    g.handle(150, Input::Frame(stale));
    let out = resync(&mut g, 200);
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(sync)] if sync.guilds[0].lobby_version == 2
    ));
    same.session_id = b"session".to_vec();
    let full = emitted_synced(&g.handle(
        240,
        Input::Frame(frame(0, server_frame::Kind::Synced(same))),
    ));
    assert_eq!(full.guilds[0].lobby, b"lobby-v2".to_vec());
}

#[test]
fn structure_events_and_versions_update_the_model() {
    use kitsulan_client_core::proto::kitsulan::guild::v1::Channel;
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    g.handle(
        20,
        Input::Frame(synced_with(5, 3, Some(structure(&[(70, "общий")])))),
    );

    let created = frame(
        1,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ChannelCreated(gw::ChannelCreated {
                channel: Some(Channel {
                    channel_id: 71,
                    guild_id: GUILD,
                    name: "флуд".into(),
                    ..Default::default()
                }),
                state: None,
            })),
        }),
    );
    g.handle(30, Input::Frame(created));
    g.handle(
        31,
        Input::Frame(stream_version(2, gw::StreamKind::Guild, GUILD, 4)),
    );
    // Версии аккаунта — подряд: 7 ждёт пропущенную 6.
    g.handle(
        32,
        Input::Frame(stream_version(3, gw::StreamKind::Account, 1, 7)),
    );

    let out = resync(&mut g, 100);
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => {
            assert_eq!(sync.account_version, 5);
            assert_eq!(sync.guilds[0].version, 4);
        }
        other => panic!("ждали Sync, пришло {other:?}"),
    }
    let full = emitted_synced(&g.handle(140, Input::Frame(synced_with(5, 4, None))));
    let names: Vec<_> = full.guilds[0]
        .structure
        .as_ref()
        .expect("структура")
        .channels
        .iter()
        .map(|c| c.name.clone())
        .collect();
    assert_eq!(names, vec!["общий", "флуд"]);

    // Пришла 6 — версия сдвигается сразу до 7.
    g.handle(
        150,
        Input::Frame(stream_version(1, gw::StreamKind::Account, 1, 6)),
    );
    g.handle(
        151,
        Input::Frame(stream_version(2, gw::StreamKind::Account, 1, 7)),
    );
    let out = resync(&mut g, 200);
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(sync)] if sync.account_version == 7
    ));
}

#[test]
fn link_channel_survives_resync_without_a_new_structure() {
    use kitsulan_client_core::proto::kitsulan::guild::v1::ChannelKind;
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let mut initial = structure(&[(70, "Календарь игр")]);
    let url = "https://games.example.org/schedule#week";
    initial.channels[0].kind = ChannelKind::Link as i32;
    initial.channels[0].url = url.into();
    g.handle(20, Input::Frame(synced_with(5, 3, Some(initial))));
    resync(&mut g, 100);
    let full = emitted_synced(&g.handle(140, Input::Frame(synced_with(5, 3, None))));
    let channel = &full.guilds[0].structure.as_ref().unwrap().channels[0];
    assert_eq!(channel.kind, ChannelKind::Link as i32);
    assert_eq!(channel.url, url);
}

#[test]
fn forum_settings_survive_resync_without_a_new_structure() {
    use kitsulan_client_core::proto::kitsulan::guild::v1::{ChannelKind, ForumSettings, ForumSort};
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    let mut initial = structure(&[(70, "турниры")]);
    let settings = ForumSettings {
        sort: Some(ForumSort::CreationTime as i32),
        require_tag: Some(true),
        match_all: Some(false),
        ..Default::default()
    };
    initial.channels[0].kind = ChannelKind::Forum as i32;
    initial.channels[0].forum = settings.encode_to_vec();
    g.handle(20, Input::Frame(synced_with(5, 3, Some(initial))));
    resync(&mut g, 100);
    let full = emitted_synced(&g.handle(140, Input::Frame(synced_with(5, 3, None))));
    let channel = &full.guilds[0].structure.as_ref().unwrap().channels[0];
    assert_eq!(channel.kind, ChannelKind::Forum as i32);
    assert_eq!(
        ForumSettings::decode(channel.forum.as_slice()).unwrap(),
        settings
    );
}

#[test]
fn guild_emojis_and_stickers_from_events_stay_in_the_model() {
    use kitsulan_client_core::proto::kitsulan::guild::v1::{GuildEmoji, GuildSticker};
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    g.handle(
        20,
        Input::Frame(synced_with(5, 3, Some(structure(&[(70, "общий")])))),
    );

    // Свои эмодзи и стикеры (Р292) — событием, списком целиком.
    let emojis = frame(
        1,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::GuildEmojisUpdated(gw::GuildEmojisUpdated {
                guild_id: GUILD,
                emojis: vec![GuildEmoji {
                    emoji_id: 9,
                    guild_id: GUILD,
                    name: "fox".into(),
                    animated: true,
                    ..Default::default()
                }],
            })),
        }),
    );
    let stickers = frame(
        2,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::GuildStickersUpdated(
                gw::GuildStickersUpdated {
                    guild_id: GUILD,
                    stickers: vec![GuildSticker {
                        sticker_id: 10,
                        guild_id: GUILD,
                        name: "ура".into(),
                        ..Default::default()
                    }],
                },
            )),
        }),
    );
    g.handle(30, Input::Frame(emojis));
    g.handle(31, Input::Frame(stickers));
    g.handle(
        32,
        Input::Frame(stream_version(3, gw::StreamKind::Guild, GUILD, 5)),
    );

    // Разница без структуры — эмодзи и стикеры из модели.
    resync(&mut g, 100);
    let full = emitted_synced(&g.handle(140, Input::Frame(synced_with(5, 5, None))));
    let structure = full.guilds[0].structure.as_ref().expect("структура");
    assert_eq!(structure.emojis[0].name, "fox");
    assert!(structure.emojis[0].animated);
    assert_eq!(structure.stickers[0].name, "ура");
}

#[test]
fn joined_guild_without_a_known_version_is_asked_in_full_and_stop_forgets_the_model() {
    use kitsulan_client_core::proto::kitsulan::guild::v1::Guild;
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    g.handle(
        20,
        Input::Frame(synced_with(5, 3, Some(structure(&[(70, "общий")])))),
    );

    // Вступил в сообщество 99: снимок есть, версии снимок не несёт.
    let joined = frame(
        1,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::GuildCreated(gw::GuildCreated {
                snapshot: Some(gw::GuildSnapshot {
                    guild: Some(Guild {
                        guild_id: 99,
                        ..Default::default()
                    }),
                    ..Default::default()
                }),
            })),
        }),
    );
    g.handle(30, Input::Frame(joined));
    let out = resync(&mut g, 100);
    match sent(&out).as_slice() {
        [client_frame::Kind::Sync(sync)] => {
            let ids: Vec<_> = sync.guilds.iter().map(|v| v.guild_id).collect();
            assert_eq!(ids, vec![GUILD]);
        }
        other => panic!("ждали Sync, пришло {other:?}"),
    }

    // Выход и новый вход — модель пустая, версии нулевые.
    g.handle(140, Input::Stop);
    g.handle(150, Input::Start);
    g.handle(150, Input::Opened);
    let out = g.handle(160, Input::Frame(hello()));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(sync)] if sync.account_version == 0 && sync.guilds.is_empty()
    ));
}

#[test]
fn heartbeat_carries_last_seq_and_dead_connection_resumes() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Frame(message_created(2, 10, 1)));
    let out = g.handle(HEARTBEAT_MS, Input::Timer(Timer::Heartbeat));
    assert!(matches!(sent(&out).as_slice(), [client_frame::Kind::Heartbeat(h)] if h.last_seq == 2));

    // Два интервала без единого кадра — закрыть самим и переподключиться.
    let out = g.handle(100 + 2 * HEARTBEAT_MS + 1, Input::Timer(Timer::Heartbeat));
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert!(out.contains(&Output::Emit(Event::State(State::Reconnecting))));
    assert!(reconnect_delay(&out).is_some());

    let out = g.handle(200_000, Input::Timer(Timer::Reconnect));
    assert_eq!(
        out,
        vec![
            Output::Open,
            Output::SetTimer {
                timer: Timer::Open,
                after_ms: 15_000
            }
        ]
    );
    g.handle(200_000, Input::Opened);
    let out = g.handle(200_010, Input::Frame(hello()));
    match sent(&out).as_slice() {
        [client_frame::Kind::Resume(resume)] => {
            assert_eq!(resume.session_id, b"session");
            assert_eq!(resume.last_seq, 2);
        }
        other => panic!("ждали Resume, пришло {other:?}"),
    }
}

#[test]
fn resumed_replay_skips_frames_already_seen() {
    let mut g = gateway();
    connect(
        &mut g,
        vec![ChannelState {
            guild_id: 1,
            channel_id: 10,
            pts: 0,
            last_message_id: 0,
        }],
    );
    g.handle(30, Input::Frame(message_created(2, 10, 1)));
    g.handle(40, Input::Closed { code: 1006 });
    g.handle(50, Input::Timer(Timer::Reconnect));
    g.handle(50, Input::Opened);
    g.handle(60, Input::Frame(hello()));
    let out = g.handle(
        70,
        Input::Frame(frame(0, server_frame::Kind::Resumed(gw::Resumed {}))),
    );
    assert!(out.contains(&Output::Emit(Event::State(State::Connected))));
    // Сервер досылает с seq 2 — уже получено; seq 3 — новое.
    assert!(
        g.handle(80, Input::Frame(message_created(2, 10, 1)))
            .is_empty()
    );
    let fresh = message_created(3, 10, 2);
    assert_eq!(
        emitted_frames(&g.handle(90, Input::Frame(fresh.clone()))),
        vec![fresh]
    );
}

#[test]
fn invalid_session_identifies_on_the_same_socket() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(30, Input::Closed { code: 1006 });
    g.handle(40, Input::Timer(Timer::Reconnect));
    g.handle(40, Input::Opened);
    g.handle(50, Input::Frame(hello()));
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            ..Default::default()
        }),
    );
    let out = g.handle(60, Input::Frame(invalid));
    assert!(
        !out.iter()
            .any(|o| matches!(o, Output::Open | Output::Close { .. }))
    );
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(_)]
    ));
}

#[test]
fn rejected_token_and_revoked_session_are_fatal() {
    for code in [4003, 4009] {
        let mut g = gateway();
        connect(&mut g, vec![]);
        let out = g.handle(30, Input::Closed { code });
        assert!(out.contains(&Output::Emit(Event::Fatal { code })));
        assert!(out.contains(&Output::Emit(Event::State(State::Disconnected))));
        assert_eq!(reconnect_delay(&out), None);
        assert!(g.handle(40, Input::Timer(Timer::Reconnect)).is_empty());
    }
}

#[test]
fn unsupported_protocol_is_fatal() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    let hello = frame(
        0,
        server_frame::Kind::Hello(gw::Hello {
            min_protocol_version: 2,
            max_protocol_version: 3,
            ..Default::default()
        }),
    );
    let out = g.handle(10, Input::Frame(hello));
    assert!(out.contains(&Output::Emit(Event::Fatal { code: 4008 })));
    assert!(sent(&out).is_empty());
}

#[test]
fn backoff_grows_to_cap_and_resets_after_stable_session() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    let mut delays = Vec::new();
    for _ in 0..8 {
        g.handle(0, Input::Opened);
        let out = g.handle(0, Input::Closed { code: 1006 });
        delays.push(reconnect_delay(&out).unwrap());
        g.handle(0, Input::Timer(Timer::Reconnect));
    }
    // Половина потолка плюс случайная доля: 250–500, 500–1000, … и не больше 16 с.
    assert!((250..=500).contains(&delays[0]), "{delays:?}");
    assert!((500..=1_000).contains(&delays[1]), "{delays:?}");
    assert!(delays.iter().all(|d| *d <= 16_000), "{delays:?}");
    assert!(delays[7] >= 8_000, "{delays:?}");

    // Сессия, которая падает сразу после Synced, паузу не сбрасывает (Ш-1)…
    g.handle(0, Input::Opened);
    g.handle(0, Input::Frame(hello()));
    g.handle(0, Input::Frame(synced(1, vec![])));
    let out = g.handle(1_000, Input::Closed { code: 1006 });
    assert!(reconnect_delay(&out).unwrap() >= 8_000);
    // …а прожившая минуту — сбрасывает.
    g.handle(10_000, Input::Timer(Timer::Reconnect));
    g.handle(10_000, Input::Opened);
    g.handle(10_000, Input::Frame(hello()));
    g.handle(10_000, Input::Frame(synced(2, vec![])));
    let out = g.handle(70_000, Input::Closed { code: 1006 });
    assert!(reconnect_delay(&out).unwrap() <= 500);
}

#[test]
fn hanging_open_is_dropped() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    let out = g.handle(15_000, Input::Timer(Timer::Open));
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert!(reconnect_delay(&out).is_some());
}

#[test]
fn watches_and_offline_presence_are_resent_after_resume() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let watch = ClientFrame {
        kind: Some(client_frame::Kind::WatchPresence(gw::WatchPresence {
            guild_id: 1,
            user_ids: vec![7, 8],
        })),
    }
    .encode_to_vec();
    assert_eq!(
        g.handle(30, Input::Send(watch.clone())),
        vec![Output::Send(watch.clone())]
    );
    g.handle(40, Input::Closed { code: 1006 });
    let dnd = ClientFrame {
        kind: Some(client_frame::Kind::UpdatePresence(gw::UpdatePresence {
            status: gw::PresenceStatus::DoNotDisturb as i32,
        })),
    }
    .encode_to_vec();
    assert!(g.handle(50, Input::Send(dnd)).is_empty());
    g.handle(60, Input::Timer(Timer::Reconnect));
    g.handle(60, Input::Opened);
    g.handle(70, Input::Frame(hello()));
    let out = g.handle(
        80,
        Input::Frame(frame(0, server_frame::Kind::Resumed(gw::Resumed {}))),
    );
    let kinds = sent(&out);
    assert!(matches!(
        kinds.as_slice(),
        [client_frame::Kind::UpdatePresence(p), client_frame::Kind::WatchPresence(w)]
            if p.status == gw::PresenceStatus::DoNotDisturb as i32 && w.user_ids == vec![7, 8]
    ));
}

#[test]
fn channels_missing_from_new_ready_are_forgotten() {
    let mut g = gateway();
    let channel = ChannelState {
        guild_id: 1,
        channel_id: 10,
        pts: 5,
        last_message_id: 0,
    };
    connect(&mut g, vec![channel]);
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
        },
    );
    // Новая сессия без канала 10: доступа больше нет.
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            ..Default::default()
        }),
    );
    g.handle(40, Input::Frame(invalid));
    g.handle(50, Input::Frame(synced(1, vec![])));
    // Канал забыт: событие с «пропуском» уже не придерживается и не догоняется.
    let event = message_created(2, 10, 9);
    assert_eq!(
        emitted_frames(&g.handle(60, Input::Frame(event.clone()))),
        vec![event]
    );
}

#[test]
fn server_reconnect_waits_the_requested_delay() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let out = g.handle(
        30,
        Input::Frame(frame(
            0,
            server_frame::Kind::Reconnect(gw::Reconnect { delay_ms: 4_000 }),
        )),
    );
    assert!(out.contains(&Output::Close { code: 4000 }));
    let delay = reconnect_delay(&out).unwrap();
    assert!((4_000..=6_000).contains(&delay), "{delay}");
    // Интерфейс узнаёт, что обрыв плановый (Р354): кадр — ему.
    assert!(
        out.iter()
            .any(|o| matches!(o, Output::Emit(Event::Frame(_)))),
        "{out:?}"
    );
}

#[test]
fn missing_hello_drops_the_socket() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    let out = g.handle(15_000, Input::Timer(Timer::Hello));
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert!(reconnect_delay(&out).is_some());
}

#[test]
fn wake_checks_liveness() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let out = g.handle(100, Input::Wake { network: true });
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Heartbeat(_)]
    ));
    assert!(out.contains(&Output::SetTimer {
        timer: Timer::Wake,
        after_ms: 2_000
    }));
    // Ответ пришёл — проверка снята.
    let ack = frame(0, server_frame::Kind::HeartbeatAck(gw::HeartbeatAck {}));
    assert!(
        g.handle(200, Input::Frame(ack))
            .contains(&Output::CancelTimer(Timer::Wake))
    );
    assert!(g.handle(2_100, Input::Timer(Timer::Wake)).is_empty());
    // Ответа нет — переподключение.
    g.handle(3_000, Input::Wake { network: true });
    assert!(
        g.handle(5_000, Input::Timer(Timer::Wake))
            .contains(&Output::Close { code: 4000 })
    );
}

#[test]
fn unknown_frame_kind_still_advances_seq() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let unknown = ServerFrame { seq: 2, kind: None }.encode_to_vec();
    assert!(g.handle(30, Input::Frame(unknown)).is_empty());
    let out = g.handle(HEARTBEAT_MS, Input::Timer(Timer::Heartbeat));
    assert!(matches!(sent(&out).as_slice(), [client_frame::Kind::Heartbeat(h)] if h.last_seq == 2));
}

#[test]
fn gap_in_loaded_channel_is_caught_up_before_held_events() {
    let mut g = gateway();
    connect(
        &mut g,
        vec![ChannelState {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
            last_message_id: 0,
        }],
    );
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
        },
    );
    let held = message_created(2, 10, 8);
    let out = g.handle(40, Input::Frame(held.clone()));
    assert_eq!(
        out,
        vec![Output::FetchChanges(Fetch {
            guild_id: 1,
            channel_id: 10,
            since_pts: 5
        })]
    );

    let body = GetChannelChangesResponse {
        result: Some(get_channel_changes_response::Result::Changes(
            ChannelChanges {
                pts: 7,
                ..Default::default()
            },
        )),
    }
    .encode_to_vec();
    let out = g.handle(
        50,
        Input::ChangesLoaded {
            channel_id: 10,
            body: body.clone(),
        },
    );
    assert_eq!(
        out,
        vec![
            Output::Emit(Event::Changes {
                guild_id: 1,
                channel_id: 10,
                body
            }),
            Output::Emit(Event::Frame(held)),
        ]
    );
}

#[test]
fn failed_catch_up_retries() {
    let mut g = gateway();
    connect(
        &mut g,
        vec![ChannelState {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
            last_message_id: 0,
        }],
    );
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
        },
    );
    g.handle(40, Input::Frame(message_created(2, 10, 9)));
    let out = g.handle(
        50,
        Input::ChangesFailed {
            channel_id: 10,
            permanent: false,
        },
    );
    assert_eq!(
        out,
        vec![Output::SetTimer {
            timer: Timer::ChangesRetry(10),
            after_ms: 3_000
        }]
    );
    let out = g.handle(3_050, Input::Timer(Timer::ChangesRetry(10)));
    assert_eq!(
        out,
        vec![Output::FetchChanges(Fetch {
            guild_id: 1,
            channel_id: 10,
            since_pts: 5
        })]
    );
}

#[test]
fn ui_frames_pass_only_in_live_session_and_presence_is_remembered() {
    let mut g = gateway();
    let typing = ClientFrame {
        kind: Some(client_frame::Kind::StartTyping(gw::StartTyping {
            guild_id: 1,
            channel_id: 10,
        })),
    }
    .encode_to_vec();
    let away = ClientFrame {
        kind: Some(client_frame::Kind::UpdatePresence(gw::UpdatePresence {
            status: gw::PresenceStatus::Idle as i32,
        })),
    }
    .encode_to_vec();
    assert!(g.handle(0, Input::Send(typing.clone())).is_empty());
    g.handle(0, Input::Send(away));
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    let out = g.handle(10, Input::Frame(hello()));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(i)] if i.status == gw::PresenceStatus::Idle as i32
    ));
    g.handle(20, Input::Frame(synced(1, vec![])));
    assert_eq!(
        g.handle(30, Input::Send(typing.clone())),
        vec![Output::Send(typing)]
    );
    // Пульс и вход — не дело интерфейса.
    let heartbeat = ClientFrame {
        kind: Some(client_frame::Kind::Heartbeat(gw::Heartbeat {
            last_seq: 99,
        })),
    }
    .encode_to_vec();
    assert!(g.handle(40, Input::Send(heartbeat)).is_empty());
}

#[test]
fn stop_closes_and_forgets_session() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let out = g.handle(30, Input::Stop);
    assert!(out.contains(&Output::Close { code: 1000 }));
    assert!(out.contains(&Output::Emit(Event::State(State::Disconnected))));
    assert!(g.handle(40, Input::Timer(Timer::Reconnect)).is_empty());
    g.handle(50, Input::Start);
    g.handle(50, Input::Opened);
    assert!(matches!(
        sent(&g.handle(60, Input::Frame(hello()))).as_slice(),
        [client_frame::Kind::Sync(_)]
    ));
}

#[test]
fn invalid_session_identifies_after_a_random_pause() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            identify_spread_ms: 5_000,
        }),
    );
    let out = g.handle(30, Input::Frame(invalid));
    assert!(sent(&out).is_empty());
    let pause = out
        .iter()
        .find_map(|o| match o {
            Output::SetTimer {
                timer: Timer::Sync,
                after_ms,
            } => Some(*after_ms),
            _ => None,
        })
        .expect("пауза перед Sync");
    assert!(pause <= 5_000);
    let out = g.handle(30 + pause, Input::Timer(Timer::Sync));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(_)]
    ));
}

#[test]
fn client_frames_keep_to_the_budget() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let typing = |channel_id| {
        ClientFrame {
            kind: Some(client_frame::Kind::StartTyping(gw::StartTyping {
                guild_id: 1,
                channel_id,
            })),
        }
        .encode_to_vec()
    };
    // «Печатает…» по каналу — не чаще раза в 4 с; другой канал — сам по себе.
    assert_eq!(g.handle(1_000, Input::Send(typing(10))).len(), 1);
    assert!(g.handle(3_000, Input::Send(typing(10))).is_empty());
    assert_eq!(g.handle(3_000, Input::Send(typing(11))).len(), 1);
    assert_eq!(g.handle(5_000, Input::Send(typing(10))).len(), 1);

    // Тот же статус и та же слежка ещё раз — не кадр.
    let online = ClientFrame {
        kind: Some(client_frame::Kind::UpdatePresence(gw::UpdatePresence {
            status: gw::PresenceStatus::Online as i32,
        })),
    }
    .encode_to_vec();
    assert!(g.handle(6_000, Input::Send(online)).is_empty());
    let watch = ClientFrame {
        kind: Some(client_frame::Kind::WatchPresence(gw::WatchPresence {
            guild_id: 1,
            user_ids: vec![7],
        })),
    }
    .encode_to_vec();
    assert_eq!(g.handle(6_000, Input::Send(watch.clone())).len(), 1);
    assert!(g.handle(7_000, Input::Send(watch)).is_empty());
}

/// Мутации, ушедшие в сокет. Конверт ядро видит байтами (Ш5.3г) — разбираем его здесь.
fn sent_mutations(outputs: &[Output]) -> Vec<gw::Mutation> {
    sent(outputs)
        .into_iter()
        .filter_map(|kind| match kind {
            client_frame::Kind::Mutation(bytes) => {
                Some(gw::Mutation::decode(bytes.as_slice()).expect("конверт мутации"))
            }
            _ => None,
        })
        .collect()
}

/// Отметки прочитанного, ушедшие мутациями: id канала и сообщения.
fn sent_acks(outputs: &[Output]) -> Vec<(u64, u64)> {
    sent_mutations(outputs)
        .into_iter()
        .filter_map(|m| match m.kind {
            Some(gw::mutation::Kind::AckRead(ack)) => Some((ack.channel_id, ack.message_id)),
            _ => None,
        })
        .collect()
}

#[test]
fn read_acks_are_coalesced_per_channel() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let ack = |message_id| Input::AckRead {
        channel_id: 10,
        message_id,
    };
    // Первое — сразу, мутацией (Ш5.3г).
    assert_eq!(sent_acks(&g.handle(1_000, ack(5))), vec![(10, 5)]);
    // Дальше в пределах 3 с — сливаются, уходит последнее по таймеру.
    assert_eq!(
        g.handle(1_500, ack(6)),
        vec![Output::SetTimer {
            timer: Timer::AckFlush(10),
            after_ms: 2_500
        }]
    );
    assert!(g.handle(2_000, ack(8)).is_empty());
    // Старое — не кадр.
    assert!(g.handle(2_100, ack(4)).is_empty());
    assert_eq!(
        sent_acks(&g.handle(4_000, Input::Timer(Timer::AckFlush(10)))),
        vec![(10, 8)]
    );
    // Ожидающее при выходе уходит сразу.
    g.handle(4_100, ack(9));
    assert_eq!(sent_acks(&g.handle(4_200, Input::Stop)), vec![(10, 9)]);
}

fn mutation_result(mutation_id: u64) -> Vec<u8> {
    frame(
        0,
        server_frame::Kind::MutationResult(gw::MutationResult {
            mutation_id,
            ..Default::default()
        }),
    )
}

#[test]
fn mutation_envelope_carries_the_request_as_is() {
    // Номер вида — `send_message` в `Mutation.kind` контракта.
    let request = msg::SendMessageRequest {
        channel_id: 70,
        content: "привет".into(),
        ..Default::default()
    };
    let mut g = gateway();
    connect(&mut g, vec![]);
    let out = g.handle(
        30,
        Input::Mutate {
            id: u64::MAX - 1,
            field: 10,
            payload: request.encode_to_vec(),
        },
    );
    match sent_mutations(&out).as_slice() {
        [m] => {
            assert_eq!((m.mutation_id, m.issued_at_ms), (u64::MAX - 1, 30));
            assert_eq!(m.kind, Some(gw::mutation::Kind::SendMessage(request)));
        }
        other => panic!("ждали мутацию, пришло {other:?}"),
    }
}

#[test]
fn mutations_wait_for_a_live_session_and_unanswered_ones_are_resent() {
    let mut g = gateway();
    // Без сессии — в очередь, не в сокет.
    g.handle(0, Input::Start);
    let early = |id| Input::Mutate {
        id,
        field: 10,
        payload: vec![],
    };
    assert!(sent(&g.handle(1, early(1))).is_empty());
    g.handle(1, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    // Сессия ожила — ушла.
    let out = g.handle(20, Input::Frame(synced(0, vec![])));
    let ids = |out: &[Output]| -> Vec<u64> {
        sent_mutations(out)
            .into_iter()
            .map(|m| m.mutation_id)
            .collect()
    };
    assert_eq!(ids(&out), vec![1]);
    assert_eq!(ids(&g.handle(30, early(2))), vec![2]);

    // Ответ на первую снимает её с очереди и уходит интерфейсу.
    let answer = mutation_result(1);
    let out = g.handle(40, Input::Frame(answer.clone()));
    assert_eq!(out, vec![Output::Emit(Event::Frame(answer))]);

    // Новая сессия — досылается только неподтверждённая вторая.
    g.handle(50, Input::Closed { code: 1006 });
    g.handle(60, Input::Timer(Timer::Reconnect));
    g.handle(60, Input::Opened);
    g.handle(70, Input::Frame(hello()));
    let out = g.handle(80, Input::Frame(synced(0, vec![])));
    assert_eq!(ids(&out), vec![2]);
}
/// Предел частоты человека (Р150): мутация не отказ, а ожидание — повтор по таймеру, интерфейс
/// узнаёт только итог. Медленный режим канала — отказ интерфейсу, как раньше.
#[test]
fn command_rate_limit_keeps_the_mutation_queued_and_retries_it() {
    use kitsulan_client_core::proto::common::{Error, ErrorCode, RateLimitScope};
    let mut g = gateway();
    connect(&mut g, vec![]);
    let mutate = |id| Input::Mutate {
        id,
        field: 10,
        payload: vec![],
    };
    g.handle(30, mutate(7));

    let limited = |id, scope: RateLimitScope| {
        frame(
            0,
            server_frame::Kind::MutationResult(gw::MutationResult {
                mutation_id: id,
                error: Some(Error {
                    code: ErrorCode::RateLimited as i32,
                    retry_after_ms: 250,
                    rate_limit_scope: scope as i32,
                    ..Default::default()
                }),
                ..Default::default()
            }),
        )
    };
    let out = g.handle(40, Input::Frame(limited(7, RateLimitScope::Command)));
    assert_eq!(
        out,
        vec![Output::SetTimer {
            timer: Timer::MutationRetry(7),
            after_ms: 250
        }]
    );

    let out = g.handle(290, Input::Timer(Timer::MutationRetry(7)));
    let ids: Vec<u64> = sent_mutations(&out)
        .into_iter()
        .map(|m| m.mutation_id)
        .collect();
    assert_eq!(ids, vec![7]);

    let answer = mutation_result(7);
    assert_eq!(
        g.handle(300, Input::Frame(answer.clone())),
        vec![Output::Emit(Event::Frame(answer))]
    );

    // Медленный режим канала — интерфейсу, с очереди снять.
    g.handle(310, mutate(8));
    let slowmode = limited(8, RateLimitScope::Channel);
    assert_eq!(
        g.handle(320, Input::Frame(slowmode.clone())),
        vec![Output::Emit(Event::Frame(slowmode))]
    );
}

fn reaction_updated(seq: u64, channel_id: u64, pts: u64) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ReactionUpdated(gw::ReactionUpdated {
                guild_id: 1,
                channel_id,
                message_id: 1,
                user_id: 2,
                emoji: "👍".into(),
                added: true,
                count: 1,
                pts,
            })),
        }),
    )
}

fn pin_updated(seq: u64, channel_id: u64, pts: u64) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::PinUpdated(gw::PinUpdated {
                guild_id: 1,
                channel_id,
                message_id: 1,
                user_id: 2,
                pinned_at_ms: 1,
                pts,
            })),
        }),
    )
}

fn reactions_cleared(seq: u64, channel_id: u64, pts: u64) -> Vec<u8> {
    frame(
        seq,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ReactionsCleared(gw::ReactionsCleared {
                guild_id: 1,
                channel_id,
                message_id: 1,
                emoji: String::new(),
                pts,
            })),
        }),
    )
}

// Снятие всех реакций (Р294) — тоже изменение канала: по `pts`, пропуск — догонка.
#[test]
fn reactions_cleared_is_ordered_by_pts() {
    let mut g = gateway();
    connect(
        &mut g,
        vec![ChannelState {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
            last_message_id: 0,
        }],
    );
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
        },
    );

    let cleared = reactions_cleared(2, 10, 6);
    let out = g.handle(40, Input::Frame(cleared.clone()));
    assert_eq!(emitted_frames(&out), vec![cleared]);
    let out = g.handle(41, Input::Frame(reactions_cleared(3, 10, 6)));
    assert!(emitted_frames(&out).is_empty());

    let out = g.handle(42, Input::Frame(reactions_cleared(4, 10, 8)));
    assert_eq!(
        out,
        vec![Output::FetchChanges(Fetch {
            guild_id: 1,
            channel_id: 10,
            since_pts: 6
        })]
    );
}

#[test]
fn reactions_and_pins_are_ordered_by_pts() {
    let mut g = gateway();
    connect(
        &mut g,
        vec![ChannelState {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
            last_message_id: 0,
        }],
    );
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 5,
        },
    );

    // Следующее изменение — применяется; повтор того же `pts` — нет.
    let reaction = reaction_updated(2, 10, 6);
    let out = g.handle(40, Input::Frame(reaction.clone()));
    assert_eq!(emitted_frames(&out), vec![reaction]);
    let out = g.handle(41, Input::Frame(reaction_updated(3, 10, 6)));
    assert!(emitted_frames(&out).is_empty());

    let pin = pin_updated(4, 10, 7);
    let out = g.handle(42, Input::Frame(pin.clone()));
    assert_eq!(emitted_frames(&out), vec![pin]);

    // Пропуск: закреп придерживается до догонки, как и сообщения.
    let held = pin_updated(5, 10, 9);
    let out = g.handle(43, Input::Frame(held.clone()));
    assert_eq!(
        out,
        vec![Output::FetchChanges(Fetch {
            guild_id: 1,
            channel_id: 10,
            since_pts: 7
        })]
    );
    let late_reaction = reaction_updated(6, 10, 10);
    assert!(emitted_frames(&g.handle(44, Input::Frame(late_reaction.clone()))).is_empty());

    let body = GetChannelChangesResponse {
        result: Some(get_channel_changes_response::Result::Changes(
            ChannelChanges {
                pts: 8,
                ..Default::default()
            },
        )),
    }
    .encode_to_vec();
    let out = g.handle(
        50,
        Input::ChangesLoaded {
            channel_id: 10,
            body: body.clone(),
        },
    );
    assert_eq!(
        out,
        vec![
            Output::Emit(Event::Changes {
                guild_id: 1,
                channel_id: 10,
                body
            }),
            Output::Emit(Event::Frame(held)),
            Output::Emit(Event::Frame(late_reaction)),
        ]
    );
}

fn subscribe(guild_id: u64, channel_id: u64, ranges: &[(u32, u32)]) -> Vec<u8> {
    ClientFrame {
        kind: Some(client_frame::Kind::SubscribeMemberList(
            gw::SubscribeMemberList {
                guild_id,
                channel_id,
                ranges: ranges
                    .iter()
                    .map(|&(start, end)| gw::RowRange { start, end })
                    .collect(),
                // Как у интерфейса (Р372): повтор после обрыва — те же байты, с признаком.
                row_ops: true,
            },
        )),
    }
    .encode_to_vec()
}

/// Обрыв и `Resumed` на новом сокете; возвращает выходы `Resumed`.
fn resume(g: &mut Gateway, at: u64) -> Vec<Output> {
    g.handle(at, Input::Closed { code: 1006 });
    g.handle(at + 10, Input::Timer(Timer::Reconnect));
    g.handle(at + 10, Input::Opened);
    g.handle(at + 20, Input::Frame(hello()));
    g.handle(
        at + 30,
        Input::Frame(frame(0, server_frame::Kind::Resumed(gw::Resumed {}))),
    )
}

fn sent_bytes(outputs: &[Output]) -> Vec<Vec<u8>> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Output::Send(bytes) => Some(bytes.clone()),
            _ => None,
        })
        .collect()
}

#[test]
fn member_list_subscriptions_are_resent_after_resumed_and_new_ready() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let watch = ClientFrame {
        kind: Some(client_frame::Kind::WatchPresence(gw::WatchPresence {
            guild_id: 1,
            user_ids: vec![7],
        })),
    }
    .encode_to_vec();
    let list = subscribe(1, 10, &[(0, 99)]);
    g.handle(30, Input::Send(watch.clone()));
    assert_eq!(
        g.handle(30, Input::Send(list.clone())),
        vec![Output::Send(list.clone())]
    );

    let out = resume(&mut g, 40);
    assert_eq!(sent_bytes(&out), vec![watch.clone(), list.clone()]);

    // Новая сессия на том же сокете: подписки остаются и уходят после `Synced`.
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            ..Default::default()
        }),
    );
    let out = g.handle(100, Input::Frame(invalid));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(_)]
    ));
    let out = g.handle(110, Input::Frame(synced(1, vec![])));
    assert_eq!(sent_bytes(&out), vec![watch, list]);
}

#[test]
fn member_list_subscription_replaces_per_guild_and_unsubscribe_forgets() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(30, Input::Send(subscribe(1, 10, &[(0, 99)])));
    // Другой канал той же гильдии заменяет прежнюю подписку.
    let other_channel = subscribe(1, 11, &[(0, 99), (200, 299)]);
    assert_eq!(g.handle(31, Input::Send(other_channel.clone())).len(), 1);
    g.handle(32, Input::Send(subscribe(2, 20, &[(0, 99)])));

    // Отписка уходит на сервер, повторная — уже не кадр.
    let unsubscribe = subscribe(2, 20, &[]);
    assert_eq!(
        g.handle(33, Input::Send(unsubscribe.clone())),
        vec![Output::Send(unsubscribe.clone())]
    );
    assert!(g.handle(34, Input::Send(unsubscribe)).is_empty());
    assert!(g.handle(35, Input::Send(subscribe(3, 30, &[]))).is_empty());

    let out = resume(&mut g, 40);
    assert_eq!(sent_bytes(&out), vec![other_channel]);
}

fn subscribe_threads(guild_id: u64, active: bool, lists: &[u64]) -> Vec<u8> {
    ClientFrame {
        kind: Some(client_frame::Kind::SubscribeThreads(gw::SubscribeThreads {
            guild_id,
            active,
            member_list_thread_ids: lists.to_vec(),
        })),
    }
    .encode_to_vec()
}

#[test]
fn thread_subscriptions_are_resent_after_resumed_and_unsubscribe_forgets() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let first = subscribe_threads(1, true, &[]);
    assert_eq!(
        g.handle(30, Input::Send(first.clone())),
        vec![Output::Send(first.clone())]
    );
    // Та же подписка ещё раз — не кадр; новая по гильдии заменяет прежнюю.
    assert!(g.handle(31, Input::Send(first)).is_empty());
    let with_list = subscribe_threads(1, true, &[100]);
    g.handle(32, Input::Send(with_list.clone()));
    g.handle(33, Input::Send(subscribe_threads(2, true, &[])));

    // Отписка уходит на сервер и забывается, повторная — не кадр.
    let unsubscribe = subscribe_threads(2, false, &[]);
    assert_eq!(
        g.handle(34, Input::Send(unsubscribe.clone())),
        vec![Output::Send(unsubscribe.clone())]
    );
    assert!(g.handle(35, Input::Send(unsubscribe)).is_empty());

    let out = resume(&mut g, 40);
    assert_eq!(sent_bytes(&out), vec![with_list]);
}

#[test]
fn legacy_member_list_deduplicates_but_row_ops_can_resync() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let ordered = subscribe(1, 10, &[(0, 99)]);
    let mut legacy = ClientFrame::decode(ordered.as_slice()).unwrap();
    let Some(client_frame::Kind::SubscribeMemberList(sub)) = &mut legacy.kind else {
        unreachable!()
    };
    sub.row_ops = false;
    let legacy = legacy.encode_to_vec();
    assert_eq!(g.handle(30, Input::Send(legacy.clone())).len(), 1);
    assert!(g.handle(31, Input::Send(legacy)).is_empty());
    for at in 32..35 {
        assert_eq!(
            sent_bytes(&g.handle(at, Input::Send(ordered.clone()))),
            vec![ordered.clone()]
        );
    }
    assert_eq!(sent_bytes(&resume(&mut g, 40)), vec![ordered]);
}

#[test]
fn member_list_subscription_keeps_to_the_budget_and_waits_for_live_session() {
    let mut g = gateway();
    // До сессии и во время входа — только запомнить.
    let early = subscribe(1, 10, &[(0, 99)]);
    assert!(g.handle(0, Input::Send(early.clone())).is_empty());
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    assert!(matches!(
        sent(&g.handle(10, Input::Frame(hello()))).as_slice(),
        [client_frame::Kind::Sync(_)]
    ));
    assert!(g.handle(15, Input::Send(early.clone())).is_empty());
    let out = g.handle(20, Input::Frame(synced(1, vec![])));
    assert_eq!(sent_bytes(&out), vec![early.clone()]);

    // Повтор с row_ops восстанавливает окно даже при неизменных диапазонах.
    assert_eq!(
        sent_bytes(&g.handle(30, Input::Send(early.clone()))),
        vec![early]
    );
    let scrolled = subscribe(1, 10, &[(100, 199)]);
    assert_eq!(g.handle(31, Input::Send(scrolled)).len(), 1);

    // Вне сессии кадры не копятся: после `Resumed` — только последнее.
    g.handle(40, Input::Closed { code: 1006 });
    assert!(
        g.handle(41, Input::Send(subscribe(1, 10, &[(0, 99)])))
            .is_empty()
    );
    let latest = subscribe(1, 10, &[(200, 299)]);
    assert!(g.handle(42, Input::Send(latest.clone())).is_empty());
    assert!(
        g.handle(43, Input::Send(subscribe(2, 20, &[(0, 99)])))
            .is_empty()
    );
    assert!(g.handle(44, Input::Send(subscribe(2, 20, &[]))).is_empty());
    g.handle(50, Input::Timer(Timer::Reconnect));
    g.handle(50, Input::Opened);
    g.handle(60, Input::Frame(hello()));
    let out = g.handle(
        70,
        Input::Frame(frame(0, server_frame::Kind::Resumed(gw::Resumed {}))),
    );
    assert_eq!(sent_bytes(&out), vec![latest]);
}

#[test]
fn member_list_update_reaches_ui_and_stop_forgets_subscriptions() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(30, Input::Send(subscribe(1, 10, &[(0, 99)])));
    let update = frame(
        0,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::MemberListUpdate(Default::default())),
        }),
    );
    let out = g.handle(31, Input::Frame(update.clone()));
    assert_eq!(emitted_frames(&out), vec![update.clone()]);
    // Мимолётное не двигает `seq`: тот же кадр снова доходит.
    assert_eq!(
        emitted_frames(&g.handle(32, Input::Frame(update.clone()))),
        vec![update]
    );

    g.handle(40, Input::Stop);
    connect(&mut g, vec![]);
    let out = g.handle(60, Input::Frame(synced(2, vec![])));
    assert!(sent(&out).is_empty());
}

// --- Запасное соединение при смене сети (Р141) ---

fn resumed() -> Vec<u8> {
    frame(0, server_frame::Kind::Resumed(gw::Resumed {}))
}

fn heartbeat_ack() -> Vec<u8> {
    frame(0, server_frame::Kind::HeartbeatAck(gw::HeartbeatAck {}))
}

fn sent_spare(outputs: &[Output]) -> Vec<client_frame::Kind> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Output::SendSpare(bytes) => ClientFrame::decode(bytes.as_slice())
                .ok()
                .and_then(|f| f.kind),
            _ => None,
        })
        .collect()
}

/// Смена сети: пульс по основному и сразу запасное; запасное открылось и прислало `Hello`.
fn wake_with_spare(g: &mut Gateway, at: u64) -> Vec<Output> {
    let out = g.handle(at, Input::Wake { network: true });
    assert!(out.contains(&Output::OpenSpare));
    assert!(out.contains(&Output::SetTimer {
        timer: Timer::Spare,
        after_ms: 15_000
    }));
    g.handle(at + 10, Input::SpareOpened);
    g.handle(at + 20, Input::SpareFrame(hello()))
}

#[test]
fn wake_opens_a_spare_and_a_live_main_cancels_it() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    let out = g.handle(100, Input::Wake { network: true });
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Heartbeat(_)]
    ));
    assert!(out.contains(&Output::OpenSpare));
    // Вторая смена сети, пока запасное в пути, — второго запасного нет.
    assert!(
        !g.handle(105, Input::Wake { network: true })
            .contains(&Output::OpenSpare)
    );
    g.handle(110, Input::SpareOpened);

    // Основное ответило раньше `Hello` запасного — запасное не нужно.
    let out = g.handle(120, Input::Frame(heartbeat_ack()));
    assert!(out.contains(&Output::CancelTimer(Timer::Wake)));
    assert!(out.contains(&Output::CloseSpare { code: 1000 }));
    assert!(g.handle(130, Input::SpareFrame(hello())).is_empty());
    assert!(g.handle(2_200, Input::Timer(Timer::Wake)).is_empty());
    assert_eq!(g.state(), State::Connected);
}

#[test]
fn silent_main_is_replaced_by_the_spare_that_resumes_first() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(30, Input::Frame(message_created(2, 10, 1)));

    let out = wake_with_spare(&mut g, 100);
    match sent_spare(&out).as_slice() {
        [client_frame::Kind::Resume(resume)] => {
            assert_eq!(resume.session_id, b"session");
            assert_eq!(resume.last_seq, 2);
            assert_eq!(resume.token, "token");
        }
        other => panic!("ждали Resume по запасному, пришло {other:?}"),
    }
    // Мутация, пока основное числится живым, ушла в него — и пропала вместе с ним.
    let out = g.handle(
        130,
        Input::Mutate {
            id: 7,
            field: 10,
            payload: vec![],
        },
    );
    assert_eq!(sent_mutations(&out).len(), 1);

    // `Resumed` по запасному: старое закрыть, запасное — основным, мутацию — снова.
    let out = g.handle(140, Input::SpareFrame(resumed()));
    let close = out.iter().position(|o| *o == Output::Close { code: 1000 });
    let promote = out.iter().position(|o| *o == Output::PromoteSpare);
    assert!(close.is_some() && close < promote, "{out:?}");
    assert!(out.contains(&Output::CancelTimer(Timer::Wake)));
    assert!(out.contains(&Output::SetTimer {
        timer: Timer::Heartbeat,
        after_ms: HEARTBEAT_MS
    }));
    assert_eq!(emitted_frames(&out), vec![resumed()]);
    let resent: Vec<u64> = sent_mutations(&out)
        .into_iter()
        .map(|m| m.mutation_id)
        .collect();
    assert_eq!(resent, vec![7]);
    // Связь не рвалась: интерфейс не видел «переподключения».
    assert!(
        !out.iter()
            .any(|o| matches!(o, Output::Emit(Event::State(_))))
    );
    assert_eq!(g.state(), State::Connected);

    // Дальше запасное — основное: повтор отсекается по `seq`, новое доходит.
    assert!(emitted_frames(&g.handle(150, Input::Frame(message_created(2, 10, 1)))).is_empty());
    assert_eq!(
        emitted_frames(&g.handle(160, Input::Frame(message_created(3, 10, 2)))).len(),
        1
    );
    assert!(g.handle(2_200, Input::Timer(Timer::Wake)).is_empty());
}

#[test]
fn spare_that_sent_resume_wins_even_if_main_answers() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    wake_with_spare(&mut g, 100);
    // `Resume` ушёл — сервер переносит сессию; ответ основного запасное не отменяет.
    let out = g.handle(130, Input::Frame(heartbeat_ack()));
    assert!(!out.contains(&Output::CloseSpare { code: 1000 }));
    let out = g.handle(140, Input::SpareFrame(resumed()));
    assert!(out.contains(&Output::Close { code: 1000 }));
    assert!(out.contains(&Output::PromoteSpare));
}

#[test]
fn main_dead_before_the_spare_is_ready_waits_for_it_without_a_pause() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    // Основное молчит срок проверки — закрыть, но переподключением служит запасное.
    let out = g.handle(2_100, Input::Timer(Timer::Wake));
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert_eq!(reconnect_delay(&out), None);
    assert_eq!(g.state(), State::Reconnecting);
    // Новая смена сети — не новое основное поверх запасного.
    assert!(
        !g.handle(2_150, Input::Wake { network: true })
            .contains(&Output::Open)
    );

    g.handle(2_200, Input::SpareOpened);
    assert_eq!(
        sent_spare(&g.handle(2_210, Input::SpareFrame(hello()))).len(),
        1
    );
    let out = g.handle(2_220, Input::SpareFrame(resumed()));
    assert!(!out.contains(&Output::Close { code: 1000 }));
    assert!(out.contains(&Output::PromoteSpare));
    assert_eq!(g.state(), State::Connected);
}

#[test]
fn failed_spare_leaves_the_decision_to_the_main_connection() {
    // Запасное закрылось до `Resume`, основное открыто — решит пульс основного.
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    let out = g.handle(110, Input::SpareClosed);
    assert!(!out.contains(&Output::Close { code: 4000 }));
    assert_eq!(reconnect_delay(&out), None);
    let out = g.handle(2_100, Input::Timer(Timer::Wake));
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert!(reconnect_delay(&out).is_some());

    // Основное уже закрыто, запасное не открылось в срок — обычное переподключение.
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    g.handle(2_100, Input::Timer(Timer::Wake));
    let out = g.handle(15_100, Input::Timer(Timer::Spare));
    assert!(out.contains(&Output::CloseSpare { code: 1000 }));
    assert!(reconnect_delay(&out).is_some());

    // `Resume` по запасному ушёл, а оно оборвалось: где сессия, неизвестно — основное тоже заново.
    let mut g = gateway();
    connect(&mut g, vec![]);
    wake_with_spare(&mut g, 100);
    let out = g.handle(130, Input::SpareClosed);
    assert!(out.contains(&Output::Close { code: 4000 }));
    assert!(reconnect_delay(&out).is_some());

    // `InvalidSession` по запасному: сервер сессию не перенёс — она у основного.
    let mut g = gateway();
    connect(&mut g, vec![]);
    wake_with_spare(&mut g, 100);
    let invalid = frame(
        0,
        server_frame::Kind::InvalidSession(gw::InvalidSession {
            resumable: false,
            ..Default::default()
        }),
    );
    let out = g.handle(130, Input::SpareFrame(invalid));
    assert!(out.contains(&Output::CloseSpare { code: 1000 }));
    assert!(!out.contains(&Output::Close { code: 4000 }));
    assert_eq!(g.state(), State::Connected);
}

#[test]
fn stop_and_fatal_close_the_spare() {
    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    assert!(
        g.handle(110, Input::Stop)
            .contains(&Output::CloseSpare { code: 1000 })
    );

    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    let out = g.handle(110, Input::Closed { code: 4003 });
    assert!(out.contains(&Output::CloseSpare { code: 1000 }));
    assert!(out.contains(&Output::Emit(Event::Fatal { code: 4003 })));
}

#[test]
fn no_spare_without_a_live_session() {
    let mut g = gateway();
    g.handle(0, Input::Start);
    g.handle(1, Input::Opened);
    g.handle(10, Input::Frame(hello()));
    // Идёт `Sync` — продолжать нечего, только проверка пульсом.
    let out = g.handle(20, Input::Wake { network: true });
    assert!(!out.contains(&Output::OpenSpare));
    assert_eq!(sent(&out).len(), 1);
}

// --- Трафик по видам кадров (Р367) ---

#[test]
fn traffic_counts_frames_and_bytes_by_kind_both_ways() {
    use kitsulan_client_core::traffic::{Direction, FrameKind, Tally};

    let kind = |frame, event| FrameKind { frame, event };
    let tally = |frames, bytes: usize| Tally {
        frames,
        bytes: bytes as u64,
    };
    let typing = ClientFrame {
        kind: Some(client_frame::Kind::StartTyping(gw::StartTyping {
            guild_id: 1,
            channel_id: 7,
        })),
    }
    .encode_to_vec();
    let event = message_created(2, 7, 1);

    let mut g = gateway();
    let mut out = g.handle(0, Input::Start);
    out.extend(g.handle(0, Input::Opened));
    out.extend(g.handle(10, Input::Frame(hello())));
    out.extend(g.handle(20, Input::Frame(synced(1, vec![]))));
    out.extend(g.handle(30, Input::Frame(event.clone())));
    // Повтор по `seq` шлюз отбросит, но байты пришли.
    out.extend(g.handle(31, Input::Frame(event.clone())));
    out.extend(g.handle(40, Input::Send(typing.clone())));
    out.extend(g.handle(50, Input::Frame(heartbeat_ack())));
    // Неразобранный кадр — вид 0.
    out.extend(g.handle(60, Input::Frame(vec![0xff, 0xff])));

    let sync = match out.iter().find(|o| matches!(o, Output::Send(_))) {
        Some(Output::Send(bytes)) => bytes.len(),
        _ => panic!("ждали Sync"),
    };
    assert!(matches!(
        sent(&out).as_slice(),
        [
            client_frame::Kind::Sync(_),
            client_frame::Kind::StartTyping(_)
        ]
    ));
    let mut tallies: Vec<_> = g.traffic().tallies().collect();
    tallies.sort_by_key(|&(direction, kind, _)| (direction, kind));
    assert_eq!(
        tallies,
        vec![
            (Direction::In, kind(0, 0), tally(1, 2)),
            (Direction::In, kind(2, 0), tally(1, hello().len())),
            (Direction::In, kind(3, 0), tally(1, heartbeat_ack().len())),
            (Direction::In, kind(4, 0), tally(1, synced(1, vec![]).len())),
            (Direction::In, kind(8, 13), tally(2, 2 * event.len())),
            (Direction::Out, kind(1, 0), tally(1, sync)),
            (Direction::Out, kind(5, 0), tally(1, typing.len())),
        ]
    );
}

#[test]
fn traffic_counts_the_spare_socket_too() {
    use kitsulan_client_core::traffic::{Direction, FrameKind};

    let mut g = gateway();
    connect(&mut g, vec![]);
    g.handle(100, Input::Wake { network: true });
    g.handle(110, Input::SpareOpened);
    let out = g.handle(120, Input::SpareFrame(hello()));
    let resume = out
        .iter()
        .find_map(|o| match o {
            Output::SendSpare(bytes) => Some(bytes.len()),
            _ => None,
        })
        .expect("Resume по запасному");
    let tallies: Vec<_> = g.traffic().tallies().collect();
    // `Hello` — по основному и по запасному; `Resume` — по запасному.
    assert!(tallies.iter().any(|&(direction, kind, tally)| {
        direction == Direction::In
            && kind == (FrameKind { frame: 2, event: 0 })
            && tally.frames == 2
    }));
    assert!(tallies.iter().any(|&(direction, kind, tally)| {
        direction == Direction::Out
            && kind == (FrameKind { frame: 2, event: 0 })
            && tally.bytes == resume as u64
    }));
}

// --- Пассивный режим (Р367) ---

fn passive(channel_ids: Vec<u64>) -> Input {
    Input::Focus(gw::Focus {
        passive: true,
        guild_id: 1,
        channel_ids,
    })
}

fn head(channel_id: u64, pts: u64) -> ChannelState {
    ChannelState {
        guild_id: 1,
        channel_id,
        pts,
        last_message_id: pts,
    }
}

fn channel_heads(heads: Vec<ChannelState>) -> Vec<u8> {
    frame(
        0,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ChannelHeads(gw::ChannelHeads { heads })),
        }),
    )
}

fn focus_frames(outputs: &[Output]) -> Vec<gw::Focus> {
    sent(outputs)
        .into_iter()
        .filter_map(|kind| match kind {
            client_frame::Kind::Focus(focus) => Some(focus),
            _ => None,
        })
        .collect()
}

fn fetches(outputs: &[Output]) -> Vec<Fetch> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Output::FetchChanges(fetch) => Some(*fetch),
            _ => None,
        })
        .collect()
}

#[test]
fn passive_mode_goes_into_sync_and_focus_follows_synced() {
    let mut g = gateway();
    // До сессии — только режим и фокус, кадров нет.
    assert!(g.handle(0, passive(vec![10])).is_empty());
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    let out = g.handle(10, Input::Frame(hello()));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(gw::Sync { passive: true, .. })]
    ));

    // Фокус у новой сессии пуст — кадр сразу после `Synced`.
    let out = g.handle(20, Input::Frame(synced(1, vec![])));
    let expected = gw::Focus {
        passive: true,
        guild_id: 1,
        channel_ids: vec![10],
    };
    assert_eq!(focus_frames(&out), vec![expected]);

    // Тот же фокус — не кадр; лишние каналы сверх 4 сервер не смотрит — ядро их не шлёт.
    assert!(g.handle(30, passive(vec![10])).is_empty());
    let out = g.handle(40, passive(vec![1, 2, 3, 4, 5, 6]));
    assert_eq!(focus_frames(&out)[0].channel_ids, vec![1, 2, 3, 4]);

    // Обычный режим — кадром; дальше фокус серверу не нужен.
    let out = g.handle(50, Input::Focus(gw::Focus::default()));
    assert_eq!(focus_frames(&out), vec![gw::Focus::default()]);
    let normal = gw::Focus {
        passive: false,
        guild_id: 1,
        channel_ids: vec![10],
    };
    assert!(focus_frames(&g.handle(60, Input::Focus(normal))).is_empty());
}

#[test]
fn normal_mode_sends_no_focus() {
    let mut g = gateway();
    let focus = gw::Focus {
        passive: false,
        guild_id: 1,
        channel_ids: vec![10],
    };
    g.handle(0, Input::Focus(focus.clone()));
    g.handle(0, Input::Start);
    g.handle(0, Input::Opened);
    let out = g.handle(10, Input::Frame(hello()));
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Sync(gw::Sync { passive: false, .. })]
    ));
    assert!(focus_frames(&g.handle(20, Input::Frame(synced(1, vec![])))).is_empty());
    let other = gw::Focus {
        channel_ids: vec![11],
        ..focus
    };
    assert!(g.handle(30, Input::Focus(other)).is_empty());
}

#[test]
fn focus_changed_offline_goes_after_resumed() {
    let mut g = gateway();
    g.handle(0, passive(vec![10]));
    connect(&mut g, vec![]);
    g.handle(30, Input::Closed { code: 1006 });
    // Без связи — запомнить, не слать.
    assert!(focus_frames(&g.handle(35, passive(vec![11]))).is_empty());
    g.handle(40, Input::Timer(Timer::Reconnect));
    g.handle(40, Input::Opened);
    g.handle(50, Input::Frame(hello()));
    let out = g.handle(60, Input::Frame(resumed()));
    assert_eq!(focus_frames(&out)[0].channel_ids, vec![11]);

    // Фокус не менялся — после `Resumed` кадра нет: сессия сервера его помнит.
    g.handle(70, Input::Closed { code: 1006 });
    g.handle(80, Input::Timer(Timer::Reconnect));
    g.handle(80, Input::Opened);
    g.handle(90, Input::Frame(hello()));
    assert!(focus_frames(&g.handle(100, Input::Frame(resumed()))).is_empty());
}

#[test]
fn heads_leave_loaded_channel_behind_until_it_is_opened() {
    let mut g = gateway();
    g.handle(0, passive(vec![10]));
    connect(&mut g, vec![head(10, 0), head(11, 0), head(12, 0)]);
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 10,
            pts: 0,
        },
    );
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 11,
            pts: 0,
        },
    );

    // Загруженный вне фокуса отстаёт, незагруженный принимает голову; кадр — интерфейсу.
    let heads = channel_heads(vec![head(11, 3), head(12, 5)]);
    let out = g.handle(40, Input::Frame(heads.clone()));
    assert!(fetches(&out).is_empty());
    assert_eq!(emitted_frames(&out), vec![heads]);

    // Открыли — догонка с его `pts`; канал в фокусе с головой — сразу.
    let open = |channel_id| Fetch {
        guild_id: 1,
        channel_id,
        since_pts: 0,
    };
    assert_eq!(fetches(&g.handle(50, passive(vec![11]))), vec![open(11)]);
    let out = g.handle(60, Input::Frame(channel_heads(vec![head(11, 4)])));
    assert!(fetches(&out).is_empty());
    g.handle(70, passive(vec![10]));
    let out = g.handle(80, Input::Frame(channel_heads(vec![head(10, 2)])));
    assert_eq!(fetches(&out), vec![open(10)]);
}

#[test]
fn read_state_after_held_mention_waits_for_the_catch_up() {
    let mut g = gateway();
    g.handle(0, passive(vec![10]));
    connect(&mut g, vec![head(10, 0), head(11, 0)]);
    g.handle(
        30,
        Input::HistoryLoaded {
            guild_id: 1,
            channel_id: 11,
            pts: 0,
        },
    );
    // Канал вне фокуса отстал по голове; упоминание приходит целиком — пропуск, догонка.
    g.handle(40, Input::Frame(channel_heads(vec![head(11, 3)])));
    let mention = message_created(2, 11, 4);
    let out = g.handle(50, Input::Frame(mention.clone()));
    assert_eq!(
        fetches(&out),
        vec![Fetch {
            guild_id: 1,
            channel_id: 11,
            since_pts: 0
        }]
    );
    // Сервер следом шлёт прочитанное с упоминанием — ждёт догонку.
    let read = frame(
        3,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ReadStateUpdated(gw::ReadStateUpdated {
                read_state: Some(msg::ReadState {
                    guild_id: 1,
                    channel_id: 11,
                    mention_count: 1,
                    ..Default::default()
                }),
            })),
        }),
    );
    assert!(emitted_frames(&g.handle(60, Input::Frame(read.clone()))).is_empty());
    // Прочитанное другого канала не ждёт.
    let other = frame(
        4,
        server_frame::Kind::Event(gw::Event {
            kind: Some(event::Kind::ReadStateUpdated(gw::ReadStateUpdated {
                read_state: Some(msg::ReadState {
                    guild_id: 1,
                    channel_id: 10,
                    ..Default::default()
                }),
            })),
        }),
    );
    assert_eq!(
        emitted_frames(&g.handle(70, Input::Frame(other.clone()))),
        vec![other]
    );

    let body = GetChannelChangesResponse {
        result: Some(get_channel_changes_response::Result::Changes(
            ChannelChanges {
                pts: 4,
                ..Default::default()
            },
        )),
    }
    .encode_to_vec();
    let out = g.handle(
        80,
        Input::ChangesLoaded {
            channel_id: 11,
            body: body.clone(),
        },
    );
    // Догонка с упоминанием, затем прочитанное; придержанное сообщение догонка покрыла.
    assert_eq!(
        out,
        vec![
            Output::Emit(Event::Changes {
                guild_id: 1,
                channel_id: 11,
                body
            }),
            Output::Emit(Event::Frame(read)),
        ]
    );
}

#[test]
fn passive_mode_opens_the_spare_only_on_network_change() {
    let mut g = gateway();
    g.handle(0, passive(vec![]));
    connect(&mut g, vec![]);
    // Возврат на экран — только пульс.
    let out = g.handle(100, Input::Wake { network: false });
    assert!(matches!(
        sent(&out).as_slice(),
        [client_frame::Kind::Heartbeat(_)]
    ));
    assert!(!out.contains(&Output::OpenSpare));
    g.handle(110, Input::Frame(heartbeat_ack()));
    assert!(
        g.handle(200, Input::Wake { network: true })
            .contains(&Output::OpenSpare)
    );

    // Обычный режим — запасное и при возврате на экран (Р141).
    let mut g = gateway();
    connect(&mut g, vec![]);
    assert!(
        g.handle(100, Input::Wake { network: false })
            .contains(&Output::OpenSpare)
    );
}
