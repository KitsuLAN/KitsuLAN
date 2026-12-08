// SPDX-License-Identifier: AGPL-3.0-or-later
// Крейты KitsuLAN в WASM для браузера: cargo с профилем wasm-release, затем wasm-bindgen
// `--target web` — как libfluxcore, без его заплаток. Каждый — своим модулем в `desktop/pkgs/<имя>`,
// импорт — `@pkgs/<имя>/...`:
//
// - ядро клиента (`clients/core`, Р64) — `kitsulan_client_core`;
// - шифрование звонков (`clients/e2e/wasm`, Ш7д) — `kitsulan_e2e`: главный поток и воркер
//   шифрования LiveKit, в ядро клиента не идёт (Р122 — его бюджет почти исчерпан).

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

/// Крейт KitsuLAN для WASM.
struct BindgenCrate {
    /// Каталог крейта относительно `desktop`.
    dir: &'static str,
    /// Имя `.wasm` после cargo (имя крейта с `_`).
    artifact: &'static str,
    /// Имя модуля в `desktop/pkgs` и его файлов.
    name: &'static str,
    /// Бюджет размера `.wasm` до сжатия — сигнализация о случайном раздувании, а не цель (Р122).
    budget: u64,
}

/// Первый замер 26.11.2026 — 149 КиБ (бюджет 192 КиБ); с моделью потоков (Ш5.3в) 27.11.2026 —
/// 242 КиБ, 73 КиБ в gzip (бюджет 256 КиБ); с главной инстанса (Ш5.4а) — 251 КиБ: бюджет 512 КиБ,
/// решение владельца. Со счётчиком трафика (Р367) 08.12.2026 — 514 КиБ, 170 КиБ в gzip: бюджет 528 КиБ,
/// решение владельца (Р371).
const CLIENT_CORE: BindgenCrate = BindgenCrate {
    dir: "../core",
    artifact: "kitsulan_client_core",
    name: "kitsulan_client_core",
    budget: 528 * 1024,
};

/// Первый замер 02.12.2026 — 273 КиБ, 129 КиБ в gzip (таблицы Ed25519 для подписи каждого пакета).
/// С ML-KEM-768 (Р366, 06.12.2026) — 350 КиБ, 151 КиБ в gzip.
const E2E: BindgenCrate = BindgenCrate {
    dir: "../e2e/wasm",
    artifact: "kitsulan_e2e_wasm",
    name: "kitsulan_e2e",
    budget: 384 * 1024,
};

pub(crate) fn build_client_core_wasm(app_dir: &Path, wasm_bindgen: &OsStr) -> Result<()> {
    build_bindgen_crate(app_dir, wasm_bindgen, &CLIENT_CORE)
}

pub(crate) fn build_e2e_wasm(app_dir: &Path, wasm_bindgen: &OsStr) -> Result<()> {
    build_bindgen_crate(app_dir, wasm_bindgen, &E2E)
}

fn build_bindgen_crate(app_dir: &Path, wasm_bindgen: &OsStr, krate: &BindgenCrate) -> Result<()> {
    let name = krate.name;
    let crate_dir = app_dir.join(krate.dir);
    let target_dir = crate_dir.join("target");
    let out_dir = app_dir.join("pkgs").join(name);
    let wasm_path = out_dir.join(format!("{name}_bg.wasm"));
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

    let temp =
        TempDir::new().with_context(|| format!("Failed to create {name} wasm-bindgen temp dir"))?;
    let bindgen_dir = temp.path().join("bindgen");
    run_wasm_bindgen(
        wasm_bindgen,
        &target_dir.join(format!(
            "wasm32-unknown-unknown/{WASM_PROFILE}/{}.wasm",
            krate.artifact
        )),
        &bindgen_dir,
        name,
    )?;

    for file in [format!("{name}.js"), format!("{name}.d.ts")] {
        let source = bindgen_dir.join(&file);
        let content = fs::read_to_string(&source)
            .with_context(|| format!("Failed to read {}", source.display()))?;
        write_with_spdx(&out_dir.join(&file), &content)?;
    }
    for file in [format!("{name}_bg.wasm"), format!("{name}_bg.wasm.d.ts")] {
        fs::copy(bindgen_dir.join(&file), out_dir.join(&file))
            .with_context(|| format!("Failed to copy {file}"))?;
    }
    let manifest = serde_json::json!({
        "name": name,
        "private": true,
        "type": "module",
        "version": "0.0.0",
        "license": "AGPL-3.0-or-later",
        "sideEffects": false,
        "main": format!("{name}.js"),
        "types": format!("{name}.d.ts"),
    });
    fs::write(out_dir.join("package.json"), format!("{manifest:#}\n"))
        .with_context(|| format!("Failed to write {}", out_dir.join("package.json").display()))?;

    let wasm_size = check_wasm_size_budget(&wasm_path, krate.budget)?;
    let comparison = match previous_wasm_size {
        Some(previous) => format!("{} -> {}", format_bytes(previous), format_bytes(wasm_size)),
        None => "no previous artifact".to_string(),
    };
    println!(
        "{name}_bg.wasm size: {comparison} (budget {})",
        format_bytes(krate.budget)
    );
    Ok(())
}
