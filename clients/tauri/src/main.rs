// SPDX-License-Identifier: AGPL-3.0-or-later
//! Оболочка KitsuLAN на Tauri 2 (Ш7в, Р254): окно с веб-клиентом и push-to-talk, когда окно не в
//! фокусе. Дальше Ш5.5 растит эту же оболочку (трей, база, passkey).
//!
//! С Tauri говорит только страница оболочки (главный фрейм): на macOS скрипты Tauri во фреймы
//! аккаунтов не внедряются. Сочетания она пересылает окну аккаунта по `kitsulan.shell.v1` (Р272).
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod discovery;
mod passkey;
mod releases;
mod shortcuts;

use std::sync::Arc;

use serde_json::Value;
use shortcuts::engine::{Engine, ShellEvent, Status, SyncPayload};
use tauri::ipc::Channel;
use tauri::{AppHandle, Manager, State, WindowEvent};
use tauri_plugin_opener::OpenerExt;

/// Получать события сочетаний и статус.
#[tauri::command]
fn shortcuts_listen(engine: State<'_, Engine>, channel: Channel<ShellEvent>) {
    engine.listen(Arc::new(move |event| {
        let _ = channel.send(event);
    }));
}

/// Привязки окна аккаунта `slot`.
#[tauri::command]
fn shortcuts_sync(engine: State<'_, Engine>, slot: String, payload: SyncPayload) {
    engine.sync(&slot, payload);
}

/// Пауза окна: не в голосе или голос в другом окне (Р273) — только отпускания.
#[tauri::command]
fn shortcuts_set_paused(engine: State<'_, Engine>, slot: String, paused: bool) {
    engine.set_paused(&slot, paused);
}

/// Окно аккаунта закрыли.
#[tauri::command]
fn shortcuts_drop(engine: State<'_, Engine>, slot: String) {
    engine.drop_client(&slot);
}

#[tauri::command]
fn shortcuts_status(engine: State<'_, Engine>) -> Status {
    engine.status()
}

#[tauri::command]
fn shortcuts_recheck(engine: State<'_, Engine>) -> Status {
    engine.recheck()
}

/// Открыть «Мониторинг ввода» в Системных настройках (Р275).
#[tauri::command]
fn open_input_monitoring_settings() {
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open")
            .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
            .spawn();
    }
}

/// Ключ доступа через системный браузер (Р315, Р331): открыть страницу `/passkey` сервера и ждать
/// ответ ключа на одноразовом адресе `127.0.0.1`. Ошибка — код: `cancelled`, `expired`, `invalid`,
/// `bad_answer`, `io`.
#[tauri::command]
async fn passkey_ceremony(
    app: AppHandle,
    page: String,
    kind: String,
    options: Value,
) -> Result<Value, String> {
    let bridge = app.state::<passkey::Bridge>();
    let prepared = bridge
        .prepare(&page, &kind, options)
        .map_err(|failure| failure.code().to_owned())?;
    let id = prepared.id;
    if app
        .opener()
        .open_url(prepared.url.as_str(), None::<&str>)
        .is_err()
    {
        bridge.finish(id);
        return Err(passkey::Failure::Io.code().to_owned());
    }
    let outcome = tauri::async_runtime::spawn_blocking(move || prepared.wait())
        .await
        .unwrap_or(Err(passkey::Failure::Io));
    app.state::<passkey::Bridge>().finish(id);
    if outcome.is_ok()
        && let Some(window) = app.get_webview_window("main")
    {
        // Ответ пришёл — человек возвращается из браузера в приложение.
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
    outcome.map_err(|failure| failure.code().to_owned())
}

/// Открыть страницу идущей церемонии ещё раз: вкладку закрыли или потеряли.
#[tauri::command]
fn passkey_reopen(app: AppHandle) {
    if let Some(url) = app.state::<passkey::Bridge>().current_url() {
        let _ = app.opener().open_url(url.as_str(), None::<&str>);
    }
}

/// Отменить идущую церемонию: `passkey_ceremony` вернёт `cancelled`.
#[tauri::command]
fn passkey_cancel(bridge: State<'_, passkey::Bridge>) {
    bridge.cancel();
}

/// Итог замеров клиента (Р333, профилирующая сборка): строка JSON дописывается в файл
/// `KITSULAN_PERF_OUT`; без переменной окружения команда ничего не делает.
#[tauri::command]
fn perf_report(json: String) {
    let Some(path) = std::env::var_os("KITSULAN_PERF_OUT") else {
        return;
    };
    use std::io::Write;
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{}", json.replace('\n', " "));
    }
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .manage(Engine::new())
        .manage(releases::Downloads::default())
        .manage(passkey::Bridge::default())
        .invoke_handler(tauri::generate_handler![
            discovery::instance_srv,
            releases::download_release,
            releases::lan::settings::release_lan,
            releases::cancel_release,
            releases::release_cache,
            releases::release_cache_budget,
            shortcuts_listen,
            shortcuts_sync,
            shortcuts_set_paused,
            shortcuts_drop,
            shortcuts_status,
            shortcuts_recheck,
            open_input_monitoring_settings,
            passkey_ceremony,
            passkey_reopen,
            passkey_cancel,
            perf_report,
        ])
        .on_window_event(|window, event| {
            // Вернулись из Системных настроек — вдруг разрешение уже дали.
            if let WindowEvent::Focused(true) = event {
                window.app_handle().state::<Engine>().recheck();
            }
        })
        .run(tauri::generate_context!())
        .expect("оболочка KitsuLAN не запустилась");
}
