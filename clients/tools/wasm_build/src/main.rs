// SPDX-License-Identifier: AGPL-3.0-or-later
// Сборка WASM-крейтов клиента KitsuLAN: `cargo run -p kitsulan-wasm-build -- --app-dir desktop`.
// Сама сборка — `app_wasm.rs` из Fluxer; ядро клиента KitsuLAN — `client_core.rs`.

mod app_wasm;
mod client_core;
mod common;

use clap::Parser;

#[derive(Parser)]
#[command(about = "Сборка WASM-крейтов клиента")]
struct Cli {
    #[command(flatten)]
    args: app_wasm::BuildAppWasmArgs,
}

fn main() {
    if let Err(error) = app_wasm::run_build_app_wasm(Cli::parse().args) {
        eprintln!("{error:?}");
        std::process::exit(1);
    }
}
