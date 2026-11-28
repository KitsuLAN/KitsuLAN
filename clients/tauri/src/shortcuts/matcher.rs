// SPDX-License-Identifier: AGPL-3.0-or-later
//! Сопоставление нажатий с сочетаниями (Ш7в, Р271): из сырых событий хука — «действие нажато /
//! отпущено». Перенос `fluxer_desktop/src/main/GlobalShortcutMatcher.ts` (clients/NOTICE.md).
//!
//! KitsuLAN: клавиша сопоставляется по физическому коду (`KeyboardEvent.code`) — его пишет запись
//! сочетания; сопоставление по символу раскладки у Fluxer не взято.
//!
//! - Модификаторы проверяются строго, только если в сочетании они есть.
//! - Отпускание приходит по той же клавише, что нажала, даже если модификатор уже отпущен.
//! - «Только модификаторы» — по удержанию левой или правой клавиши (или обеих — `both_sides`).
//! - Пауза (`Policy::ReleaseOnly`) не создаёт нажатий, отпускания идут.

use std::collections::{HashMap, HashSet};

use serde::Deserialize;

use super::keys::{self, ModifierKind};

/// Модификаторы события или сочетания.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Mods {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    pub meta: bool,
}

impl Mods {
    fn any(self) -> bool {
        self.ctrl || self.alt || self.shift || self.meta
    }

    fn has(self, kind: ModifierKind) -> bool {
        match kind {
            ModifierKind::Ctrl => self.ctrl,
            ModifierKind::Alt => self.alt,
            ModifierKind::Shift => self.shift,
            ModifierKind::Meta => self.meta,
        }
    }

    /// Добавить модификатор клавиши, которую сейчас нажали (на Windows флаг ещё не выставлен).
    #[cfg_attr(not(target_os = "windows"), allow(dead_code))]
    pub fn with(mut self, kind: Option<ModifierKind>) -> Self {
        match kind {
            Some(ModifierKind::Ctrl) => self.ctrl = true,
            Some(ModifierKind::Alt) => self.alt = true,
            Some(ModifierKind::Shift) => self.shift = true,
            Some(ModifierKind::Meta) => self.meta = true,
            None => {}
        }
        self
    }
}

/// Сочетание из клиента (`GlobalShortcutCombo`).
#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Combo {
    #[serde(default)]
    pub key: String,
    #[serde(default)]
    pub code: Option<String>,
    #[serde(default)]
    pub ctrl: bool,
    #[serde(default)]
    pub alt: bool,
    #[serde(default)]
    pub shift: bool,
    #[serde(default)]
    pub meta: bool,
    #[serde(default)]
    pub mouse_button: Option<u8>,
    #[serde(default)]
    pub modifier_only: bool,
    #[serde(default)]
    pub both_sides: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Trigger {
    Key { code: String },
    Mouse { button: u8 },
    ModifierOnly { kinds: Vec<ModifierKind>, both_sides: bool },
}

/// Привязка: источник (строка настроек клиента), действие, условие.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Binding {
    source_id: String,
    action: String,
    trigger: Trigger,
    mods: Mods,
}

impl Binding {
    /// Привязка из сочетания; сочетание, которое нельзя сопоставить, — `None`.
    pub fn from_combo(source_id: &str, action: &str, combo: &Combo) -> Option<Self> {
        let mods = Mods { ctrl: combo.ctrl, alt: combo.alt, shift: combo.shift, meta: combo.meta };
        let trigger = if let Some(button) = combo.mouse_button {
            Trigger::Mouse { button }
        } else {
            let code = combo
                .code
                .clone()
                .filter(|code| !code.is_empty())
                .or_else(|| keys::us_layout_key_to_code(&combo.key));
            if combo.modifier_only {
                let own = code.as_deref().and_then(keys::modifier_kind);
                let kinds: Vec<ModifierKind> = ModifierKind::ALL
                    .into_iter()
                    .filter(|&kind| mods.has(kind) || Some(kind) == own)
                    .collect();
                if kinds.is_empty() {
                    return None;
                }
                let both_sides = combo.both_sides && kinds.len() == 1;
                Trigger::ModifierOnly { kinds, both_sides }
            } else {
                Trigger::Key { code: code? }
            }
        };
        Some(Self { source_id: source_id.to_owned(), action: action.to_owned(), trigger, mods })
    }
}

/// Нажата или отпущена.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Press,
    Release,
}

impl Phase {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Press => "press",
            Self::Release => "release",
        }
    }
}

/// Переход сочетания.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub source_id: String,
    pub action: String,
    pub phase: Phase,
}

/// Клавиша из хука: `raw` — её код в хуке, по нему же приходит отпускание.
#[derive(Clone, Debug)]
pub struct KeyEvent {
    pub down: bool,
    pub code: Option<&'static str>,
    pub raw: u32,
    pub mods: Mods,
}

/// Кнопка мыши из хука.
#[derive(Clone, Debug)]
pub struct MouseEvent {
    pub down: bool,
    pub button: u8,
    pub mods: Mods,
}

/// Создавать ли нажатия: на паузе — только отпускания.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Policy {
    PressAndRelease,
    ReleaseOnly,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Press {
    Key(u32),
    Mouse(u8),
    ModifierOnly,
}

/// Состояние сочетаний одного клиента.
#[derive(Default)]
pub struct Matcher {
    bindings: Vec<Binding>,
    pressed: HashMap<String, Press>,
    held_modifiers: HashSet<&'static str>,
}

impl Matcher {
    pub fn has_bindings(&self) -> bool {
        !self.bindings.is_empty()
    }

    /// Заменить привязки. Нажатое, у которого сочетание изменилось или пропало, отпускается.
    pub fn set_bindings(&mut self, next: Vec<Binding>) -> Vec<Transition> {
        let mut unique: Vec<Binding> = Vec::with_capacity(next.len());
        for binding in next {
            if !unique.iter().any(|b| b.source_id == binding.source_id) {
                unique.push(binding);
            }
        }
        let mut released = Vec::new();
        let pressed: Vec<String> = self.pressed.keys().cloned().collect();
        for source_id in pressed {
            let previous = self.binding(&source_id).cloned();
            let replacement = unique.iter().find(|b| b.source_id == source_id);
            if previous.is_some() && previous.as_ref() == replacement {
                continue;
            }
            self.pressed.remove(&source_id);
            if let Some(previous) = previous {
                released.push(transition(&previous, Phase::Release));
            }
        }
        self.bindings = unique;
        released
    }

    pub fn handle_key(&mut self, event: &KeyEvent, policy: Policy) -> Vec<Transition> {
        let held = event.code.filter(|code| keys::modifier_kind(code).is_some());
        self.reconcile_modifiers(event.mods, if event.down { held } else { None });

        if !event.down {
            if let Some(code) = held {
                self.held_modifiers.remove(code);
            }
            let mut transitions = Vec::new();
            let released: Vec<String> = self
                .pressed
                .iter()
                .filter(|(_, press)| **press == Press::Key(event.raw))
                .map(|(source_id, _)| source_id.clone())
                .collect();
            for source_id in released {
                self.pressed.remove(&source_id);
                if let Some(binding) = self.binding(&source_id) {
                    transitions.push(transition(binding, Phase::Release));
                }
            }
            transitions.extend(self.release_unsatisfied_modifier_only());
            return transitions;
        }

        let mut transitions = self.release_unsatisfied_modifier_only();
        let satisfied_before = self.satisfied_modifier_only();
        if let Some(code) = held {
            self.held_modifiers.insert(code);
        }
        if policy == Policy::ReleaseOnly {
            return transitions;
        }
        let mut pressed = Vec::new();
        for binding in &self.bindings {
            if self.pressed.contains_key(&binding.source_id) {
                continue;
            }
            match &binding.trigger {
                Trigger::ModifierOnly { kinds, both_sides } => {
                    if satisfied_before.contains(&binding.source_id)
                        || !self.modifier_only_satisfied(kinds, *both_sides)
                    {
                        continue;
                    }
                    pressed.push((binding.clone(), Press::ModifierOnly));
                }
                Trigger::Key { code } => {
                    if event.code != Some(code.as_str()) || !mods_match(binding.mods, event.mods) {
                        continue;
                    }
                    pressed.push((binding.clone(), Press::Key(event.raw)));
                }
                Trigger::Mouse { .. } => {}
            }
        }
        for (binding, press) in pressed {
            self.pressed.insert(binding.source_id.clone(), press);
            transitions.push(transition(&binding, Phase::Press));
        }
        transitions
    }

    pub fn handle_mouse(&mut self, event: &MouseEvent, policy: Policy) -> Vec<Transition> {
        self.reconcile_modifiers(event.mods, None);
        let mut transitions = self.release_unsatisfied_modifier_only();
        if !event.down {
            let released: Vec<String> = self
                .pressed
                .iter()
                .filter(|(_, press)| **press == Press::Mouse(event.button))
                .map(|(source_id, _)| source_id.clone())
                .collect();
            for source_id in released {
                self.pressed.remove(&source_id);
                if let Some(binding) = self.binding(&source_id) {
                    transitions.push(transition(binding, Phase::Release));
                }
            }
            return transitions;
        }
        if policy == Policy::ReleaseOnly {
            return transitions;
        }
        let pressed: Vec<Binding> = self
            .bindings
            .iter()
            .filter(|binding| {
                binding.trigger == Trigger::Mouse { button: event.button }
                    && !self.pressed.contains_key(&binding.source_id)
                    && mods_match(binding.mods, event.mods)
            })
            .cloned()
            .collect();
        for binding in pressed {
            self.pressed.insert(binding.source_id.clone(), Press::Mouse(event.button));
            transitions.push(transition(&binding, Phase::Press));
        }
        transitions
    }

    /// Отпустить всё нажатое: хук остановлен, клиент ушёл, система отключила tap.
    pub fn release_all(&mut self) -> Vec<Transition> {
        let transitions = self
            .pressed
            .keys()
            .filter_map(|source_id| self.binding(source_id))
            .map(|binding| transition(binding, Phase::Release))
            .collect();
        self.pressed.clear();
        self.held_modifiers.clear();
        transitions
    }

    fn binding(&self, source_id: &str) -> Option<&Binding> {
        self.bindings.iter().find(|b| b.source_id == source_id)
    }

    // Флаг модификатора снят — его клавиши больше не держатся (отпускание могло потеряться).
    fn reconcile_modifiers(&mut self, mods: Mods, pressing: Option<&'static str>) {
        for kind in ModifierKind::ALL {
            if mods.has(kind) {
                continue;
            }
            for code in kind.codes() {
                if Some(code) != pressing {
                    self.held_modifiers.remove(code);
                }
            }
        }
    }

    fn release_unsatisfied_modifier_only(&mut self) -> Vec<Transition> {
        let candidates: Vec<String> = self
            .pressed
            .iter()
            .filter(|(_, press)| **press == Press::ModifierOnly)
            .map(|(source_id, _)| source_id.clone())
            .collect();
        let mut transitions = Vec::new();
        for source_id in candidates {
            let binding = self.binding(&source_id).cloned();
            if let Some(Binding { trigger: Trigger::ModifierOnly { kinds, both_sides }, .. }) = &binding
                && self.modifier_only_satisfied(kinds, *both_sides)
            {
                continue;
            }
            self.pressed.remove(&source_id);
            if let Some(binding) = binding {
                transitions.push(transition(&binding, Phase::Release));
            }
        }
        transitions
    }

    fn satisfied_modifier_only(&self) -> HashSet<String> {
        self.bindings
            .iter()
            .filter(|binding| match &binding.trigger {
                Trigger::ModifierOnly { kinds, both_sides } => {
                    self.modifier_only_satisfied(kinds, *both_sides)
                }
                _ => false,
            })
            .map(|binding| binding.source_id.clone())
            .collect()
    }

    fn modifier_only_satisfied(&self, kinds: &[ModifierKind], both_sides: bool) -> bool {
        kinds.iter().all(|kind| {
            let [left, right] = kind.codes();
            let (left, right) = (self.held_modifiers.contains(left), self.held_modifiers.contains(right));
            if both_sides { left && right } else { left || right }
        })
    }
}

fn mods_match(expected: Mods, actual: Mods) -> bool {
    !expected.any() || expected == actual
}

fn transition(binding: &Binding, phase: Phase) -> Transition {
    Transition { source_id: binding.source_id.clone(), action: binding.action.clone(), phase }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn combo(code: &str) -> Combo {
        Combo {
            key: String::new(),
            code: Some(code.to_owned()),
            ctrl: false,
            alt: false,
            shift: false,
            meta: false,
            mouse_button: None,
            modifier_only: false,
            both_sides: false,
        }
    }

    fn key(down: bool, code: &'static str, raw: u32, mods: Mods) -> KeyEvent {
        KeyEvent { down, code: Some(code), raw, mods }
    }

    fn phases(transitions: &[Transition]) -> Vec<(&str, Phase)> {
        transitions.iter().map(|t| (t.action.as_str(), t.phase)).collect()
    }

    const NONE: Mods = Mods { ctrl: false, alt: false, shift: false, meta: false };
    const CTRL: Mods = Mods { ctrl: true, alt: false, shift: false, meta: false };

    #[test]
    fn push_to_talk_press_and_release() {
        let mut m = Matcher::default();
        m.set_bindings(vec![Binding::from_combo("ptt", "voice_push_to_talk", &combo("KeyV")).unwrap()]);
        let p = Policy::PressAndRelease;
        assert_eq!(phases(&m.handle_key(&key(true, "KeyV", 9, NONE), p)), [("voice_push_to_talk", Phase::Press)]);
        // Автоповтор — без второго нажатия.
        assert!(m.handle_key(&key(true, "KeyV", 9, NONE), p).is_empty());
        assert_eq!(phases(&m.handle_key(&key(false, "KeyV", 9, NONE), p)), [("voice_push_to_talk", Phase::Release)]);
        assert!(m.handle_key(&key(true, "KeyB", 11, NONE), p).is_empty());
    }

    #[test]
    fn modifiers_strict_only_when_set_and_release_without_modifier() {
        let mut m = Matcher::default();
        let mut with_ctrl = combo("KeyV");
        with_ctrl.ctrl = true;
        m.set_bindings(vec![Binding::from_combo("a", "mute", &with_ctrl).unwrap()]);
        let p = Policy::PressAndRelease;
        assert!(m.handle_key(&key(true, "KeyV", 9, NONE), p).is_empty());
        m.handle_key(&key(false, "KeyV", 9, NONE), p);
        assert_eq!(phases(&m.handle_key(&key(true, "KeyV", 9, CTRL), p)), [("mute", Phase::Press)]);
        // Ctrl отпущен раньше клавиши — отпускание всё равно по клавише.
        assert_eq!(phases(&m.handle_key(&key(false, "KeyV", 9, NONE), p)), [("mute", Phase::Release)]);
    }

    #[test]
    fn modifier_only_and_both_sides() {
        let mut m = Matcher::default();
        let mut alt = combo("AltLeft");
        alt.modifier_only = true;
        m.set_bindings(vec![Binding::from_combo("ptt", "ptt", &alt).unwrap()]);
        let p = Policy::PressAndRelease;
        let alt_mods = Mods { alt: true, ..NONE };
        assert_eq!(phases(&m.handle_key(&key(true, "AltRight", 61, alt_mods), p)), [("ptt", Phase::Press)]);
        assert_eq!(phases(&m.handle_key(&key(false, "AltRight", 61, NONE), p)), [("ptt", Phase::Release)]);

        let mut both = combo("ShiftLeft");
        both.modifier_only = true;
        both.both_sides = true;
        m.set_bindings(vec![Binding::from_combo("ptt", "ptt", &both).unwrap()]);
        let shift = Mods { shift: true, ..NONE };
        assert!(m.handle_key(&key(true, "ShiftLeft", 56, shift), p).is_empty());
        assert_eq!(phases(&m.handle_key(&key(true, "ShiftRight", 60, shift), p)), [("ptt", Phase::Press)]);
        assert_eq!(phases(&m.handle_key(&key(false, "ShiftLeft", 56, shift), p)), [("ptt", Phase::Release)]);
    }

    #[test]
    fn mouse_pause_and_rebinding_while_held() {
        let mut m = Matcher::default();
        let mut side = combo("");
        side.mouse_button = Some(3);
        m.set_bindings(vec![Binding::from_combo("ptt", "ptt", &side).unwrap()]);
        // Пауза: нажатия нет.
        let down = MouseEvent { down: true, button: 3, mods: NONE };
        assert!(m.handle_mouse(&down, Policy::ReleaseOnly).is_empty());
        let up = MouseEvent { down: false, button: 3, mods: NONE };
        m.handle_mouse(&up, Policy::PressAndRelease);
        assert_eq!(phases(&m.handle_mouse(&down, Policy::PressAndRelease)), [("ptt", Phase::Press)]);
        // Сочетание сменили, пока кнопку держат, — отпустить.
        let released = m.set_bindings(vec![Binding::from_combo("ptt", "ptt", &combo("KeyV")).unwrap()]);
        assert_eq!(phases(&released), [("ptt", Phase::Release)]);
        // То же сочетание — нажатое держится.
        m.handle_key(&key(true, "KeyV", 9, NONE), Policy::PressAndRelease);
        assert!(m.set_bindings(vec![Binding::from_combo("ptt", "ptt", &combo("KeyV")).unwrap()]).is_empty());
        assert_eq!(phases(&m.release_all()), [("ptt", Phase::Release)]);
    }

    #[test]
    fn combo_without_code_uses_us_layout_and_unknown_is_skipped() {
        let mut by_key = combo("");
        by_key.code = None;
        by_key.key = "v".to_owned();
        assert!(Binding::from_combo("a", "b", &by_key).is_some());
        by_key.key = "Ы".to_owned();
        assert!(Binding::from_combo("a", "b", &by_key).is_none());
    }
}
