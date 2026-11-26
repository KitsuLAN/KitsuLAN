// SPDX-License-Identifier: AGPL-3.0-or-later
//! Типы Protobuf из контракта `proto/` (Р67): protox разбирает схему без protoc, prost-build
//! пишет код в OUT_DIR. Сгенерированное не коммитится — расходиться со схемой нечему.

use std::path::PathBuf;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../proto");
    println!("cargo:rerun-if-changed={}", root.display());
    // Шлюз тянет за собой остальные пакеты, в том числе команды сообщений (догонка каналов).
    let descriptors = protox::compile(["kitsulan/gateway/v1/gateway.proto"], [&root])?;
    prost_build::Config::new().compile_fds(descriptors)?;
    Ok(())
}
