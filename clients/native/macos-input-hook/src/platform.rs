// SPDX-License-Identifier: AGPL-3.0-or-later
// Из fluxer_desktop/native/macos-input-hook (clients/NOTICE.md); KitsuLAN: без napi — события идут в
// обработчик `EventSink`, а не в функцию JS.

use std::collections::BTreeSet;
use std::ffi::c_void;
use std::ptr;
use std::sync::{
    Arc, Mutex, MutexGuard,
    atomic::{AtomicBool, AtomicPtr, AtomicU64, Ordering},
    mpsc::{Receiver, Sender, channel},
};
use std::thread::{self, JoinHandle};

use core_foundation::base::TCFType;
use core_foundation::mach_port::CFMachPortRef;
use core_foundation::runloop::{CFRunLoop, kCFRunLoopCommonModes};
use core_graphics::event::{
    CGEvent, CGEventTap, CGEventTapLocation, CGEventTapOptions, CGEventTapPlacement,
    CGEventTapProxy, CGEventType, CallbackResult, EventField,
};

use crate::caps_lock_hid::CapsLockHidListener;
use crate::keymap;
use crate::modifiers::{self, Modifiers};
use crate::mouse::{self, CgEventType, Classification};

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGEventTapEnable(tap: CFMachPortRef, enable: bool);
}

/// Вид события хука.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InputEventKind {
    KeyDown,
    KeyUp,
    MouseDown,
    MouseUp,
}

/// Событие хука: клавиша (виртуальный код macOS) или кнопка мыши, с модификаторами в момент события.
#[derive(Debug, Clone)]
pub struct InputEventPayload {
    pub kind: InputEventKind,
    pub mods: Modifiers,
    pub keycode: u32,
    pub key_name: String,
    pub button: u8,
    pub x: i32,
    pub y: i32,
    pub has_xy: bool,
}

/// Куда хук отдаёт события. Вызывается из потока хука: обработчик должен быть быстрым — положить
/// событие в канал и вернуться, иначе система отключит tap по таймауту.
pub type EventSink = Arc<dyn Fn(InputEventPayload) + Send + Sync>;

type EventTsfn = EventSink;

struct WorkerState {
    run_loop: CFRunLoop,
    join: JoinHandle<()>,
}

/// Хук ввода macOS: `CGEventTap` только на чтение в своём потоке с `CFRunLoop`.
pub struct InputHook {
    tsfn: EventTsfn,
    state: Mutex<Option<WorkerState>>,
}

impl InputHook {
    pub fn new(sink: EventSink) -> Self {
        Self {
            tsfn: sink,
            state: Mutex::new(None),
        }
    }

    /// Запустить; уже запущен — `Ok`. Без «Мониторинга ввода» — ошибка: tap не создаётся.
    pub fn start(&self) -> Result<(), String> {
        let mut guard = self
            .state
            .lock()
            .map_err(|_| "input hook state mutex poisoned".to_owned())?;
        if guard.is_some() {
            return Ok(());
        }

        let (loop_tx, loop_rx): (Sender<std::result::Result<CFRunLoop, String>>, Receiver<_>) =
            channel();
        let tsfn = self.tsfn.clone();
        let join = thread::Builder::new()
            .name("macos-input-hook".to_owned())
            .spawn(move || worker_main(tsfn, loop_tx))
            .map_err(|err| format!("InputHook.start failed: thread spawn failed: {err}"))?;

        let run_loop = match loop_rx.recv() {
            Ok(Ok(run_loop)) => run_loop,
            Ok(Err(err)) => {
                let _ = join.join();
                return Err(format!("InputHook.start failed: {err}"));
            }
            Err(_) => {
                let _ = join.join();
                return Err("InputHook.start failed: worker exited before signalling".to_owned());
            }
        };

        *guard = Some(WorkerState { run_loop, join });
        Ok(())
    }

    pub fn stop(&self) {
        let state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        if let Some(WorkerState { run_loop, join }) = state {
            run_loop.stop();
            let _ = join.join();
        }
    }
}

impl Drop for InputHook {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.state.lock()
            && let Some(WorkerState { run_loop, join }) = guard.take()
        {
            run_loop.stop();
            let _ = join.join();
        }
    }
}

const EVENTS_OF_INTEREST: &[CGEventType] = &[
    CGEventType::KeyDown,
    CGEventType::KeyUp,
    CGEventType::FlagsChanged,
    CGEventType::LeftMouseDown,
    CGEventType::LeftMouseUp,
    CGEventType::RightMouseDown,
    CGEventType::RightMouseUp,
    CGEventType::OtherMouseDown,
    CGEventType::OtherMouseUp,
];

const CAPS_LOCK_KEYCODE: u16 = 0x39;

fn worker_main(tsfn: EventTsfn, loop_tx: Sender<std::result::Result<CFRunLoop, String>>) {
    let tap_ref = Arc::new(AtomicPtr::new(ptr::null_mut()));
    let last_flags = Arc::new(AtomicU64::new(0));
    let caps_lock_via_hid = Arc::new(AtomicBool::new(false));
    let dispatcher = EventDispatcher {
        tsfn: tsfn.clone(),
        tap_ref: tap_ref.clone(),
        last_flags: last_flags.clone(),
        caps_lock_via_hid: caps_lock_via_hid.clone(),
        held: Mutex::new(HeldInputs::default()),
    };
    let tap_result = CGEventTap::new(
        CGEventTapLocation::Session,
        CGEventTapPlacement::HeadInsertEventTap,
        CGEventTapOptions::ListenOnly,
        EVENTS_OF_INTEREST.to_vec(),
        move |proxy, event_type, event| dispatcher.dispatch(proxy, event_type, event),
    );

    let tap = match tap_result {
        Ok(tap) => tap,
        Err(()) => {
            let _ = loop_tx.send(Err(
                "CGEventTapCreate returned NULL (accessibility permission denied?)".to_owned(),
            ));
            return;
        }
    };

    let loop_source = match tap.mach_port().create_runloop_source(0) {
        Ok(source) => source,
        Err(()) => {
            let _ = loop_tx.send(Err("CFMachPortCreateRunLoopSource returned NULL".to_owned()));
            return;
        }
    };

    let run_loop = CFRunLoop::get_current();
    unsafe { run_loop.add_source(&loop_source, kCFRunLoopCommonModes) };
    tap_ref.store(
        tap.mach_port().as_concrete_TypeRef().cast::<c_void>(),
        Ordering::Release,
    );
    tap.enable();

    let caps_tsfn = tsfn.clone();
    let caps_flags = last_flags.clone();
    let caps_listener = CapsLockHidListener::start(Box::new(move |pressed| {
        let payload = caps_lock_payload(pressed, caps_flags.load(Ordering::Relaxed));
        caps_tsfn(payload);
    }));
    caps_lock_via_hid.store(caps_listener.is_some(), Ordering::Release);

    if loop_tx.send(Ok(run_loop)).is_err() {
        tap_ref.store(ptr::null_mut(), Ordering::Release);
        return;
    }

    CFRunLoop::run_current();
    tap_ref.store(ptr::null_mut(), Ordering::Release);
    drop(caps_listener);
    drop(tap);
    drop(loop_source);
}

fn caps_lock_payload(pressed: bool, flags: u64) -> InputEventPayload {
    InputEventPayload {
        kind: if pressed {
            InputEventKind::KeyDown
        } else {
            InputEventKind::KeyUp
        },
        mods: modifiers::from_flags(flags),
        keycode: u32::from(CAPS_LOCK_KEYCODE),
        key_name: keymap::keycode_name_or_fallback(CAPS_LOCK_KEYCODE),
        button: 0,
        x: 0,
        y: 0,
        has_xy: false,
    }
}

#[derive(Default)]
struct HeldInputs {
    keys: BTreeSet<u16>,
    buttons: BTreeSet<u8>,
}

impl HeldInputs {
    fn track(&mut self, payload: &InputEventPayload) {
        #[allow(clippy::cast_possible_truncation)]
        let keycode = payload.keycode as u16;
        match payload.kind {
            InputEventKind::KeyDown => {
                self.keys.insert(keycode);
            }
            InputEventKind::KeyUp => {
                self.keys.remove(&keycode);
            }
            InputEventKind::MouseDown => {
                self.buttons.insert(payload.button);
            }
            InputEventKind::MouseUp => {
                self.buttons.remove(&payload.button);
            }
        }
    }

    fn take_releases(&mut self) -> Vec<InputEventPayload> {
        let mods = modifiers::from_flags(0);
        let keys = std::mem::take(&mut self.keys)
            .into_iter()
            .map(|keycode| key_payload(InputEventKind::KeyUp, keycode, mods));
        let buttons =
            std::mem::take(&mut self.buttons)
                .into_iter()
                .map(|button| InputEventPayload {
                    kind: InputEventKind::MouseUp,
                    mods,
                    keycode: 0,
                    key_name: String::new(),
                    button,
                    x: 0,
                    y: 0,
                    has_xy: false,
                });
        keys.chain(buttons).collect()
    }
}

fn key_payload(kind: InputEventKind, keycode: u16, mods: Modifiers) -> InputEventPayload {
    InputEventPayload {
        kind,
        mods,
        keycode: u32::from(keycode),
        key_name: keymap::keycode_name_or_fallback(keycode),
        button: 0,
        x: 0,
        y: 0,
        has_xy: false,
    }
}

struct EventDispatcher {
    tsfn: EventTsfn,
    tap_ref: Arc<AtomicPtr<c_void>>,
    last_flags: Arc<AtomicU64>,
    caps_lock_via_hid: Arc<AtomicBool>,
    held: Mutex<HeldInputs>,
}

impl EventDispatcher {
    fn dispatch(
        &self,
        _proxy: CGEventTapProxy,
        event_type: CGEventType,
        event: &CGEvent,
    ) -> CallbackResult {
        match event_type {
            CGEventType::TapDisabledByTimeout | CGEventType::TapDisabledByUserInput => {
                self.reenable_tap();
                self.release_all();
                return CallbackResult::Keep;
            }
            _ => {}
        }

        let flags = event.get_flags();
        self.last_flags.store(flags.bits(), Ordering::Relaxed);
        let mods = modifiers::from_flags(flags.bits());
        let Some(cls) = CgEventType::from_u32(event_type as u32) else {
            return CallbackResult::Keep;
        };

        match cls {
            CgEventType::KeyDown | CgEventType::KeyUp => {
                let raw = event.get_integer_value_field(EventField::KEYBOARD_EVENT_KEYCODE);
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                let keycode = (raw as u64) as u16;
                let kind = if matches!(cls, CgEventType::KeyDown) {
                    InputEventKind::KeyDown
                } else {
                    InputEventKind::KeyUp
                };
                self.send_key(kind, keycode, mods);
            }
            CgEventType::FlagsChanged => {
                let raw = event.get_integer_value_field(EventField::KEYBOARD_EVENT_KEYCODE);
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                let keycode = (raw as u64) as u16;
                if keycode == CAPS_LOCK_KEYCODE {
                    if self.caps_lock_via_hid.load(Ordering::Acquire) {
                        return CallbackResult::Keep;
                    }
                    self.send_key(InputEventKind::KeyDown, keycode, mods);
                    self.send_key(InputEventKind::KeyUp, keycode, mods);
                    return CallbackResult::Keep;
                }
                let was_held = self.held().keys.contains(&keycode);
                let Some(is_down) =
                    modifiers::modifier_key_down_from_flags(keycode, flags.bits(), was_held)
                else {
                    return CallbackResult::Keep;
                };
                let kind = if is_down {
                    InputEventKind::KeyDown
                } else {
                    InputEventKind::KeyUp
                };
                self.send_key(kind, keycode, mods);
            }
            CgEventType::LeftMouseDown
            | CgEventType::LeftMouseUp
            | CgEventType::RightMouseDown
            | CgEventType::RightMouseUp
            | CgEventType::OtherMouseDown
            | CgEventType::OtherMouseUp => {
                let raw_button =
                    event.get_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER);
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                let other_btn = (raw_button as u64) as u32;
                if let Classification::Button(b) = mouse::classify(cls, other_btn) {
                    let point = event.location();
                    #[allow(clippy::cast_possible_truncation)]
                    let payload = InputEventPayload {
                        kind: if mouse::is_down(cls) {
                            InputEventKind::MouseDown
                        } else {
                            InputEventKind::MouseUp
                        },
                        mods,
                        keycode: 0,
                        key_name: String::new(),
                        button: b,
                        x: point.x as i32,
                        y: point.y as i32,
                        has_xy: true,
                    };
                    self.send(payload);
                }
            }
        }

        CallbackResult::Keep
    }

    fn send_key(&self, kind: InputEventKind, keycode: u16, mods: Modifiers) {
        self.send(key_payload(kind, keycode, mods));
    }

    fn held(&self) -> MutexGuard<'_, HeldInputs> {
        self.held
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn send(&self, payload: InputEventPayload) {
        self.held().track(&payload);
        (self.tsfn)(payload);
    }

    fn release_all(&self) {
        let releases = self.held().take_releases();
        for payload in releases {
            (self.tsfn)(payload);
        }
    }

    fn reenable_tap(&self) {
        let tap: CFMachPortRef = self.tap_ref.load(Ordering::Acquire).cast();
        if !tap.is_null() {
            unsafe { CGEventTapEnable(tap, true) };
        }
    }
}

/// Есть ли «Мониторинг ввода» (ListenEvent) — у Fluxer функция названа `has_accessibility_permission`.
pub fn has_listen_permission() -> bool {
    objc2_core_graphics::CGPreflightListenEventAccess()
}
