// SPDX-License-Identifier: AGPL-3.0-or-later
// Команды оболочки — в манифест прав: каждая разрешена окну явно (capabilities/main.json).
fn main() {
    tauri_build::try_build(tauri_build::Attributes::new().app_manifest(
        tauri_build::AppManifest::new().commands(&[
            "instance_srv",
            "download_release",
            "release_lan",
            "cancel_release",
            "release_cache",
            "release_cache_budget",
            "shortcuts_listen",
            "shortcuts_sync",
            "shortcuts_set_paused",
            "shortcuts_drop",
            "shortcuts_status",
            "shortcuts_recheck",
            "open_input_monitoring_settings",
            "passkey_ceremony",
            "passkey_reopen",
            "passkey_cancel",
            "perf_report",
        ]),
    ))
    .expect("tauri-build");
}
