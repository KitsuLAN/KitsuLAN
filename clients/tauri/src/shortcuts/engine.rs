// SPDX-License-Identifier: AGPL-3.0-or-later
//! Движок глобальных сочетаний (Ш7в, Р271, Р273, Р275): клиенты — окна аккаунтов оболочки (по месту
//! `slot`), у каждого свой матчер и пауза. Хук ввода работает, только пока у кого-то есть привязки.
//! В страницу уходят только переходы «действие нажато / отпущено» и статус — системные нажатия
//! остаются здесь. Урезанный перенос `fluxer_desktop/src/main/GlobalShortcutsEngine.ts`
//! (clients/NOTICE.md).

use std::collections::HashMap;
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};

use super::matcher::{Binding, Combo, KeyEvent, Matcher, MouseEvent, Policy, Transition};

/// Привязки клиента (`GlobalShortcutsSyncPayload`): описания действий оболочке не нужны.
#[derive(Debug, Deserialize)]
pub struct SyncPayload {
    pub bindings: Vec<SyncBinding>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncBinding {
    pub source_id: String,
    pub action: String,
    pub combo: Combo,
}

/// Статус для клиента (`GlobalShortcutsStatus`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub backend: &'static str,
    pub platform: &'static str,
    pub linux: Option<()>,
    pub hooks_active: bool,
    pub hook_error: Option<&'static str>,
    pub supports_mouse_buttons: bool,
    pub supports_modifier_only: bool,
}

/// Событие для страницы оболочки.
#[derive(Clone, Debug, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum ShellEvent {
    Shortcut {
        slot: String,
        action: String,
        source_id: String,
        phase: &'static str,
    },
    Status {
        status: Status,
    },
}

/// Событие хука в виде матчера.
pub enum HookEvent {
    Key(KeyEvent),
    Mouse(MouseEvent),
}

type Emit = Arc<dyn Fn(ShellEvent) + Send + Sync>;

const WATCH_INTERVAL: Duration = Duration::from_secs(1);
/// Пауза часов больше этого — машина спала.
const SLEEP_GAP: Duration = Duration::from_secs(5);

#[derive(Default)]
struct Client {
    matcher: Matcher,
    paused: bool,
}

struct State {
    clients: HashMap<String, Client>,
    hook: Option<platform::Hook>,
    hook_error: Option<&'static str>,
    status_sent: Option<Status>,
    emit: Option<Emit>,
    asked_permission: bool,
}

/// Движок; живёт в состоянии Tauri.
#[derive(Clone)]
pub struct Engine {
    state: Arc<Mutex<State>>,
    events: Sender<HookEvent>,
}

impl Engine {
    pub fn new() -> Self {
        let (events, rx) = mpsc::channel();
        let engine = Self {
            state: Arc::new(Mutex::new(State {
                clients: HashMap::new(),
                hook: None,
                hook_error: None,
                status_sent: None,
                emit: None,
                asked_permission: false,
            })),
            events,
        };
        let worker = engine.clone();
        thread::Builder::new()
            .name("kitsulan-shortcuts".to_owned())
            .spawn(move || worker.run(rx))
            .expect("поток сочетаний");
        let watcher = engine.clone();
        thread::Builder::new()
            .name("kitsulan-shortcuts-watch".to_owned())
            .spawn(move || watcher.watch_sleep_and_lock())
            .expect("поток сна и блокировки");
        engine
    }

    // Сон и блокировка экрана: отпускания клавиш хук может не увидеть — PTT держал бы микрофон
    // открытым. Раз в секунду: часы прыгнули (машина спала) или экран заблокирован — отпустить всё.
    fn watch_sleep_and_lock(&self) {
        let mut last = SystemTime::now();
        let mut was_locked = false;
        loop {
            thread::sleep(WATCH_INTERVAL);
            let now = SystemTime::now();
            let slept = now.duration_since(last).map_or(true, |gap| gap > SLEEP_GAP);
            last = now;
            let locked = platform::screen_locked();
            if slept || (locked && !was_locked) {
                self.release_all();
            }
            was_locked = locked;
        }
    }

    /// Отпустить всё нажатое у всех окон.
    pub fn release_all(&self) {
        let mut state = self.lock();
        for (slot, transitions) in release_everything(&mut state) {
            emit_transitions(&state, &slot, transitions);
        }
    }

    /// Куда слать события страницы; новый получатель заменяет старый (страница перезагрузилась).
    pub fn listen(&self, emit: Emit) {
        let mut state = self.lock();
        state.emit = Some(emit);
        state.status_sent = None;
        self.publish_status(&mut state);
    }

    pub fn sync(&self, slot: &str, payload: SyncPayload) {
        let bindings = payload
            .bindings
            .iter()
            .filter_map(|b| Binding::from_combo(&b.source_id, &b.action, &b.combo))
            .collect();
        let mut state = self.lock();
        let released = state.clients.entry(slot.to_owned()).or_default().matcher.set_bindings(bindings);
        emit_transitions(&state, slot, released);
        self.refresh(&mut state);
    }

    pub fn set_paused(&self, slot: &str, paused: bool) {
        let mut state = self.lock();
        state.clients.entry(slot.to_owned()).or_default().paused = paused;
    }

    /// Окно аккаунта ушло — его нажатое отпускается, привязки снимаются.
    pub fn drop_client(&self, slot: &str) {
        let mut state = self.lock();
        if let Some(mut client) = state.clients.remove(slot) {
            let released = client.matcher.release_all();
            emit_transitions(&state, slot, released);
        }
        self.refresh(&mut state);
    }

    pub fn status(&self) -> Status {
        status_of(&self.lock())
    }

    /// Попробовать включить хук снова — например, когда окно получило фокус после настроек.
    pub fn recheck(&self) -> Status {
        let mut state = self.lock();
        if state.hook.is_none() {
            state.hook_error = None;
        }
        self.refresh(&mut state);
        status_of(&state)
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    // Хук — пока есть привязки. Без «Мониторинга ввода» (macOS) — системный запрос один раз, дальше
    // статус `permission`: оболочка покажет «Открыть настройки».
    fn refresh(&self, state: &mut State) {
        let wanted = state.clients.values().any(|client| client.matcher.has_bindings());
        if wanted && state.hook.is_none() && state.hook_error.is_none() {
            if !platform::permitted(&mut state.asked_permission) {
                state.hook_error = Some("permission");
            } else {
                match platform::start(self.events.clone()) {
                    Ok(hook) => state.hook = Some(hook),
                    Err(error) => {
                        eprintln!("kitsulan-tauri: хук ввода не запустился: {error}");
                        state.hook_error = Some(if platform::permission_missing() {
                            "permission"
                        } else {
                            "start-failed"
                        });
                    }
                }
            }
        } else if !wanted {
            state.hook_error = None;
            if let Some(hook) = state.hook.take() {
                platform::stop(hook);
                let releases = release_everything(state);
                for (slot, transitions) in releases {
                    emit_transitions(state, &slot, transitions);
                }
            }
        }
        self.publish_status(state);
    }

    fn publish_status(&self, state: &mut State) {
        let status = status_of(state);
        if state.status_sent.as_ref() != Some(&status) {
            if let Some(emit) = &state.emit {
                emit(ShellEvent::Status { status: status.clone() });
            }
            state.status_sent = Some(status);
        }
    }

    fn run(self, rx: Receiver<HookEvent>) {
        for event in rx {
            let mut state = self.lock();
            let slots: Vec<String> = state.clients.keys().cloned().collect();
            for slot in slots {
                let Some(client) = state.clients.get_mut(&slot) else { continue };
                let policy = if client.paused { Policy::ReleaseOnly } else { Policy::PressAndRelease };
                let transitions = match &event {
                    HookEvent::Key(key) => client.matcher.handle_key(key, policy),
                    HookEvent::Mouse(mouse) => client.matcher.handle_mouse(mouse, policy),
                };
                emit_transitions(&state, &slot, transitions);
            }
        }
    }
}

fn release_everything(state: &mut State) -> Vec<(String, Vec<Transition>)> {
    state
        .clients
        .iter_mut()
        .map(|(slot, client)| (slot.clone(), client.matcher.release_all()))
        .collect()
}

fn emit_transitions(state: &State, slot: &str, transitions: Vec<Transition>) {
    let Some(emit) = &state.emit else { return };
    for t in transitions {
        emit(ShellEvent::Shortcut {
            slot: slot.to_owned(),
            action: t.action,
            source_id: t.source_id,
            phase: t.phase.as_str(),
        });
    }
}

fn status_of(state: &State) -> Status {
    Status {
        backend: platform::BACKEND,
        platform: platform::PLATFORM,
        linux: None,
        hooks_active: state.hook.is_some(),
        hook_error: state.hook_error,
        supports_mouse_buttons: true,
        supports_modifier_only: true,
    }
}

#[cfg(target_os = "macos")]
mod platform {
    use std::sync::Arc;
    use std::sync::mpsc::Sender;

    use kitsulan_macos_input_hook::{self as hook, InputEvent, InputEventKind, InputHook, Permission};

    use super::HookEvent;
    use crate::shortcuts::keys;
    use crate::shortcuts::matcher::{KeyEvent, Mods, MouseEvent};

    pub const BACKEND: &str = "macos";
    pub const PLATFORM: &str = "macos";

    pub type Hook = InputHook;

    /// Есть ли «Мониторинг ввода»; не спрашивали — спросить системным запросом, один раз.
    pub fn permitted(asked: &mut bool) -> bool {
        if hook::has_listen_permission() {
            return true;
        }
        if !*asked && hook::input_monitoring_status() == Permission::NotDetermined {
            *asked = true;
            hook::request_input_monitoring();
        }
        hook::has_listen_permission()
    }

    pub fn permission_missing() -> bool {
        !hook::has_listen_permission()
    }

    /// Экран заблокирован: ключ `CGSSessionScreenIsLocked` словаря сессии CoreGraphics.
    pub fn screen_locked() -> bool {
        use core_foundation::base::{CFType, TCFType};
        use core_foundation::boolean::CFBoolean;
        use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
        use core_foundation::string::CFString;

        #[link(name = "CoreGraphics", kind = "framework")]
        unsafe extern "C" {
            fn CGSessionCopyCurrentDictionary() -> CFDictionaryRef;
        }
        let raw = unsafe { CGSessionCopyCurrentDictionary() };
        if raw.is_null() {
            return false;
        }
        let session: CFDictionary<CFString, CFType> = unsafe { CFDictionary::wrap_under_create_rule(raw) };
        session
            .find(CFString::from_static_string("CGSSessionScreenIsLocked"))
            .and_then(|value| value.downcast::<CFBoolean>())
            .is_some_and(bool::from)
    }

    pub fn start(events: Sender<HookEvent>) -> Result<Hook, String> {
        let hook = InputHook::new(Arc::new(move |event| {
            if let Some(event) = translate(&event) {
                let _ = events.send(event);
            }
        }));
        hook.start()?;
        Ok(hook)
    }

    pub fn stop(hook: Hook) {
        hook.stop();
    }

    fn translate(event: &InputEvent) -> Option<HookEvent> {
        let mods = Mods { ctrl: event.mods.ctrl, alt: event.mods.alt, shift: event.mods.shift, meta: event.mods.meta };
        Some(match event.kind {
            InputEventKind::KeyDown | InputEventKind::KeyUp => HookEvent::Key(KeyEvent {
                down: event.kind == InputEventKind::KeyDown,
                code: keys::macos_code(u16::try_from(event.keycode).ok()?),
                raw: event.keycode,
                mods,
            }),
            InputEventKind::MouseDown | InputEventKind::MouseUp => HookEvent::Mouse(MouseEvent {
                down: event.kind == InputEventKind::MouseDown,
                button: event.button,
                mods,
            }),
        })
    }
}

#[cfg(target_os = "windows")]
mod platform {
    use std::sync::Arc;
    use std::sync::mpsc::Sender;

    use kitsulan_windows_input_hook::{EventKind, InputHook, QueuedEvent};

    use super::HookEvent;
    use crate::shortcuts::keys;
    use crate::shortcuts::matcher::{KeyEvent, Mods, MouseEvent};

    pub const BACKEND: &str = "windows";
    pub const PLATFORM: &str = "windows";
    // Символ без клавиши (VK_PACKET) — не клавиша, его не сопоставить.
    const VK_PACKET: u32 = 0xe7;
    const VK_RAW_PREFIX: u32 = 0x1_0000;

    pub type Hook = InputHook;

    pub fn permitted(_asked: &mut bool) -> bool {
        true
    }

    pub fn permission_missing() -> bool {
        false
    }

    // На защищённом рабочем столе (Win+L) низкоуровневые хуки событий не получают; отпускания
    // при блокировке — позже, через WTS-уведомления; сон ловит скачок часов.
    pub fn screen_locked() -> bool {
        false
    }

    pub fn start(events: Sender<HookEvent>) -> Result<Hook, String> {
        let hook = InputHook::new(Arc::new(move |event| {
            if let Some(event) = translate(&event) {
                let _ = events.send(event);
            }
        }));
        hook.start()?;
        Ok(hook)
    }

    pub fn stop(hook: Hook) {
        hook.stop();
    }

    fn translate(event: &QueuedEvent) -> Option<HookEvent> {
        let mods = Mods { ctrl: event.ctrl, alt: event.alt, shift: event.shift, meta: event.meta };
        Some(match event.kind {
            EventKind::KeyDown | EventKind::KeyUp => {
                if event.keycode == VK_PACKET {
                    return None;
                }
                let down = event.kind == EventKind::KeyDown;
                let code = keys::windows_code(event.scan_code, event.extended, event.keycode);
                // Флаг своего модификатора Windows выставляет после нажатия — добавить сразу.
                let own = if down { code.and_then(keys::modifier_kind) } else { None };
                HookEvent::Key(KeyEvent {
                    down,
                    code,
                    raw: if event.scan_code == 0 {
                        VK_RAW_PREFIX | event.keycode
                    } else {
                        keys::windows_scan_key(event.scan_code, event.extended)
                    },
                    mods: mods.with(own),
                })
            }
            EventKind::MouseDown | EventKind::MouseUp => HookEvent::Mouse(MouseEvent {
                down: event.kind == EventKind::MouseDown,
                button: event.button,
                mods,
            }),
        })
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
mod platform {
    use std::sync::mpsc::Sender;

    use super::HookEvent;

    // Оболочки для Linux пока нет (Р254): хука нет, клиент остаётся с PTT в фокусе.
    pub const BACKEND: &str = "none";
    pub const PLATFORM: &str = "linux";

    pub struct Hook;

    pub fn permitted(_asked: &mut bool) -> bool {
        true
    }

    pub fn permission_missing() -> bool {
        false
    }

    pub fn screen_locked() -> bool {
        false
    }

    pub fn start(_events: Sender<HookEvent>) -> Result<Hook, String> {
        Err("на Linux хука ввода пока нет".to_owned())
    }

    pub fn stop(_hook: Hook) {}
}
