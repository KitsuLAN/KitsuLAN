// SPDX-License-Identifier: AGPL-3.0-or-later
//! Типы Protobuf из контракта `proto/` (Р67): protox разбирает схему без protoc, prost-build
//! пишет код в OUT_DIR. Сгенерированное не коммитится — расходиться со схемой нечему.

use std::path::PathBuf;

use prost_types::field_descriptor_proto::Type;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../proto");
    println!("cargo:rerun-if-changed={}", root.display());
    // Шлюз тянет за собой остальные пакеты, в том числе команды сообщений (догонка каналов).
    let mut descriptors = protox::compile(["kitsulan/gateway/v1/gateway.proto"], [&root])?;
    // Мутацию (Ш5.3г) ядро не разбирает: конверт собирает само, тело — из интерфейса.
    opaque(&mut descriptors, "ClientFrame", "mutation");
    // Главную инстанса (Ш5.4а) ядро хранит и отдаёт интерфейсу как есть.
    opaque(&mut descriptors, "Synced", "home");
    // Участников группы и настройки читает только интерфейс (1.11а).
    opaque(&mut descriptors, "Synced", "direct_groups");
    opaque(&mut descriptors, "Event", "direct_group_changed");
    // Список друзей для выбора участников тоже разбирает только интерфейс.
    opaque(&mut descriptors, "Synced", "friendships");
    opaque(&mut descriptors, "Event", "friendship_updated");
    opaque(&mut descriptors, "InstanceHomeUpdated", "page");
    // Настройки аккаунта (Р388) читает только интерфейс. Сохраняем даже
    // пустое сообщение: отсутствие поля в дельте означает «без изменений».
    for (message, field) in [
        ("Synced", "user_settings"),
        ("UserSettingsUpdated", "settings"),
    ] {
        opaque_in(&mut descriptors, "kitsulan.gateway.v1", message, field).proto3_optional =
            Some(true);
    }
    // Лобби сообщества (Ш5.4в2) — так же: байтами, по версии.
    opaque(&mut descriptors, "GuildSync", "lobby");
    opaque(&mut descriptors, "GuildSnapshot", "lobby");
    opaque(&mut descriptors, "GuildLobbyUpdated", "page");
    // Список участников ядро не разбирает: операции по строкам (Р372) — интерфейсу байтами.
    opaque(&mut descriptors, "MemberListUpdate", "ops");
    // Голос и трибуны (Р421) разбирает интерфейс. Ядро только очищает список при
    // смене снимка. Сохраняем поля подключения, включая тему и приглашение, как есть.
    for message in ["GuildSnapshot", "GuildSync", "DirectCall"] {
        opaque(&mut descriptors, message, "voice_states");
    }
    opaque(&mut descriptors, "VoiceStateUpdated", "state");
    // Настройки форума читает только интерфейс. Сохраняем их и в снимке, и в событиях.
    opaque_in(&mut descriptors, "kitsulan.guild.v1", "Channel", "forum");
    // Ветки (Р360): ядру нужны только головы их потоков и подписка — сами ветки и участники
    // идут интерфейсу байтами.
    for (message, field) in [
        ("GuildSnapshot", "threads"),
        ("GuildSync", "threads"),
        ("ThreadCreated", "thread"),
        ("ThreadUpdated", "thread"),
        ("ThreadListSync", "threads"),
        ("ThreadMemberUpdated", "member"),
        ("ThreadMembersUpdated", "added"),
        ("ThreadMemberList", "members"),
    ] {
        opaque(&mut descriptors, message, field);
    }
    opaque_in(
        &mut descriptors,
        "kitsulan.message.v1",
        "GetHistoryResponse",
        "thread_starter",
    );
    // Из сообщения ядру нужны только сообщество и канал (`pts` событий): вложенное — интерфейсу байтами,
    // бюджет WASM (Р122) на кодек содержимого сообщений не тратится.
    for field in [
        "attachments",
        "reply_to",
        "reactions",
        "embeds",
        "call",
        "stickers",
        "release",
        "forward",
        "torrents",
        "crosspost",
        "follow",
        "thread",
        "thread_notice",
    ] {
        opaque_in(&mut descriptors, "kitsulan.message.v1", "Message", field);
    }
    prost_build::Config::new().compile_fds(descriptors)?;
    Ok(())
}

/// Поле, которое ядро не разбирает, для ядра — байты: на проводе вложенное сообщение и байты
/// одинаковы, а типизированное поле потянуло бы в WASM кодек чужих сообщений. Пустые байты и
/// отсутствие поля для ядра неразличимы — такие поля читаются по версии, а не по наличию.
fn opaque(descriptors: &mut prost_types::FileDescriptorSet, message: &str, field: &str) {
    opaque_in(descriptors, "kitsulan.gateway.v1", message, field);
}

/// То же в другом пакете контракта.
fn opaque_in<'a>(
    descriptors: &'a mut prost_types::FileDescriptorSet,
    package: &str,
    message: &str,
    field: &str,
) -> &'a mut prost_types::FieldDescriptorProto {
    let found = descriptors
        .file
        .iter_mut()
        .filter(|file| file.package() == package)
        .flat_map(|file| file.message_type.iter_mut())
        .filter(|m| m.name() == message)
        .flat_map(|m| m.field.iter_mut())
        .find(|f| f.name() == field)
        .unwrap_or_else(|| panic!("{message}.{field} в контракте"));
    found.set_type(Type::Bytes);
    found.type_name = None;
    found
}
