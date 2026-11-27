// SPDX-License-Identifier: AGPL-3.0-or-later
// Ядро клиента KitsuLAN (`clients/core`, Р64) в WASM для браузера: cargo с профилем wasm-release,
// затем wasm-bindgen `--target web` — как libfluxcore, без его заплаток. Результат — в
// `desktop/pkgs/kitsulan_client_core`, импорт — `@pkgs/kitsulan_client_core/...`.

use crate::app_wasm::{
    WASM_PROFILE, check_wasm_size_budget, file_size, format_bytes, run_wasm_bindgen,
    write_with_spdx,
};
use crate::common::{CommandSpec, run_command};
use anyhow::{Context, Result};
use std::ffi::OsStr;
use std::fs;
use std::path::Path;
use tempfile::TempDir;

const NAME: &str = "kitsulan_client_core";
/// Бюджет размера `.wasm` до сжатия — сигнализация о случайном раздувании, а не цель (Р122). Первый
/// замер 26.11.2026 — 149 КиБ (бюджет 192 КиБ); с моделью потоков (Ш5.3в) 27.11.2026 — 242 КиБ, 73 КиБ
/// в gzip (бюджет 256 КиБ); с главной инстанса (Ш5.4а) — 251 КиБ: бюджет 512 КиБ, решение владельца.
const WASM_SIZE_BUDGET_BYTES: u64 = 512 * 1024;

pub(crate) fn build_client_core_wasm(app_dir: &Path, wasm_bindgen: &OsStr) -> Result<()> {
    let crate_dir = app_dir.join("../core");
    let target_dir = crate_dir.join("target");
    let out_dir = app_dir.join("pkgs").join(NAME);
    let wasm_path = out_dir.join(format!("{NAME}_bg.wasm"));
    let previous_wasm_size = file_size(&wasm_path)?;
    fs::create_dir_all(&out_dir)
        .with_context(|| format!("Failed to create {}", out_dir.display()))?;

    run_command(
        CommandSpec::new("cargo")
            .args([
                "build",
                "--profile",
                WASM_PROFILE,
                "--locked",
                "--target",
                "wasm32-unknown-unknown",
                "--manifest-path",
            ])
            .arg(crate_dir.join("Cargo.toml"))
            .env("CARGO_TARGET_DIR", target_dir.as_os_str())
            .current_dir(&crate_dir),
    )?;

    let temp = TempDir::new().context("Failed to create client core wasm-bindgen temp dir")?;
    let bindgen_dir = temp.path().join("bindgen");
    run_wasm_bindgen(
        wasm_bindgen,
        &target_dir.join(format!("wasm32-unknown-unknown/{WASM_PROFILE}/{NAME}.wasm")),
        &bindgen_dir,
        NAME,
    )?;

    for file in [format!("{NAME}.js"), format!("{NAME}.d.ts")] {
        let source = bindgen_dir.join(&file);
        let content = fs::read_to_string(&source)
            .with_context(|| format!("Failed to read {}", source.display()))?;
        write_with_spdx(&out_dir.join(&file), &content)?;
    }
    for file in [format!("{NAME}_bg.wasm"), format!("{NAME}_bg.wasm.d.ts")] {
        fs::copy(bindgen_dir.join(&file), out_dir.join(&file))
            .with_context(|| format!("Failed to copy {file}"))?;
    }
    let manifest = serde_json::json!({
        "name": NAME,
        "private": true,
        "type": "module",
        "version": "0.0.0",
        "license": "AGPL-3.0-or-later",
        "sideEffects": false,
        "main": format!("{NAME}.js"),
        "types": format!("{NAME}.d.ts"),
    });
    fs::write(out_dir.join("package.json"), format!("{manifest:#}\n"))
        .with_context(|| format!("Failed to write {}", out_dir.join("package.json").display()))?;

    let wasm_size = check_wasm_size_budget(&wasm_path, WASM_SIZE_BUDGET_BYTES)?;
    let comparison = match previous_wasm_size {
        Some(previous) => format!("{} -> {}", format_bytes(previous), format_bytes(wasm_size)),
        None => "no previous artifact".to_string(),
    };
    println!(
        "{NAME}_bg.wasm size: {comparison} (budget {})",
        format_bytes(WASM_SIZE_BUDGET_BYTES)
    );
    Ok(())
}
