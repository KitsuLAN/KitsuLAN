// SPDX-License-Identifier: AGPL-3.0-or-later
//! Хук ввода macOS (Ш7в): все нажатия клавиш и кнопок мыши в системе, без перехвата — для
//! push-to-talk, когда окно не в фокусе. Из `fluxer_desktop/native/macos-input-hook` и `mac-tcc`
//! (clients/NOTICE.md); KitsuLAN: без napi — события идут в обработчик, разрешение — функциями.
//!
//! Нужен «Мониторинг ввода» (ListenEvent): без него tap не создаётся. В полях паролей (Secure Event
//! Input) система прячет клавиши от всех tap.
#![cfg_attr(not(target_os = "macos"), allow(dead_code))]

mod keymap;
mod modifiers;
mod mouse;

#[cfg(target_os = "macos")]
mod caps_lock_hid;
#[cfg(target_os = "macos")]
mod platform;

pub use modifiers::Modifiers;
#[cfg(target_os = "macos")]
pub use platform::{EventSink, InputEventKind, InputEventPayload as InputEvent, InputHook};

/// Состояние разрешения «Мониторинг ввода».
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Permission {
    Granted,
    Denied,
    NotDetermined,
}

/// Что известно о «Мониторинге ввода» сейчас, без запроса.
pub fn input_monitoring_status() -> Permission {
    #[cfg(target_os = "macos")]
    {
        use objc2_io_kit::{IOHIDCheckAccess, IOHIDRequestType};
        // 0 — разрешено, 1 — запрещено, остальное — не спрашивали (IOHIDAccessType).
        match IOHIDCheckAccess(IOHIDRequestType::ListenEvent).0 {
            0 => Permission::Granted,
            1 => Permission::Denied,
            _ => Permission::NotDetermined,
        }
    }
    #[cfg(not(target_os = "macos"))]
    {
        Permission::NotDetermined
    }
}

/// Попросить «Мониторинг ввода»: системный запрос появляется один раз, дальше — только Системные
/// настройки.
pub fn request_input_monitoring() -> Permission {
    #[cfg(target_os = "macos")]
    {
        use objc2_io_kit::{IOHIDRequestAccess, IOHIDRequestType};
        if IOHIDRequestAccess(IOHIDRequestType::ListenEvent) {
            Permission::Granted
        } else {
            Permission::Denied
        }
    }
    #[cfg(not(target_os = "macos"))]
    {
        Permission::NotDetermined
    }
}

/// Есть ли разрешение по проверке CoreGraphics — ей верит сам tap.
pub fn has_listen_permission() -> bool {
    #[cfg(target_os = "macos")]
    {
        platform::has_listen_permission()
    }
    #[cfg(not(target_os = "macos"))]
    {
        false
    }
}
