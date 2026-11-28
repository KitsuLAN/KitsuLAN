// SPDX-License-Identifier: AGPL-3.0-or-later
//! Оболочка KitsuLAN на Tauri 2 (Ш7в, Р254): окно с веб-клиентом и push-to-talk, когда окно не в
//! фокусе. Дальше Ш5.5 растит эту же оболочку (трей, база, passkey).
//!
//! С Tauri говорит только страница оболочки (главный фрейм): на macOS скрипты Tauri во фреймы
//! аккаунтов не внедряются. Сочетания она пересылает окну аккаунта по `kitsulan.shell.v1` (Р272).
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod shortcuts;

use std::sync::Arc;

use shortcuts::engine::{Engine, ShellEvent, Status, SyncPayload};
use tauri::ipc::Channel;
use tauri::{Manager, State, WindowEvent};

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

fn main() {
    tauri::Builder::default()
        .manage(Engine::new())
        .invoke_handler(tauri::generate_handler![
            shortcuts_listen,
            shortcuts_sync,
            shortcuts_set_paused,
            shortcuts_drop,
            shortcuts_status,
            shortcuts_recheck,
            open_input_monitoring_settings,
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
