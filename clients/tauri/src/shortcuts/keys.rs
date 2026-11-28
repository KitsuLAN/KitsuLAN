// SPDX-License-Identifier: AGPL-3.0-or-later
//! Коды клавиш (Ш7в): перевод кодов хуков в `KeyboardEvent.code` и модификаторы. Перенос помощников
//! `fluxer_desktop/src/main/GlobalShortcutKeys.ts` (clients/NOTICE.md).

use super::tables;

/// Вид модификатора; у каждого — левая и правая клавиша.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum ModifierKind {
    Ctrl,
    Alt,
    Shift,
    Meta,
}

impl ModifierKind {
    pub const ALL: [Self; 4] = [Self::Ctrl, Self::Alt, Self::Shift, Self::Meta];

    /// Коды левой и правой клавиши.
    pub fn codes(self) -> [&'static str; 2] {
        match self {
            Self::Ctrl => ["ControlLeft", "ControlRight"],
            Self::Alt => ["AltLeft", "AltRight"],
            Self::Shift => ["ShiftLeft", "ShiftRight"],
            Self::Meta => ["MetaLeft", "MetaRight"],
        }
    }
}

/// Какой модификатор у клавиши с этим кодом.
pub fn modifier_kind(code: &str) -> Option<ModifierKind> {
    ModifierKind::ALL
        .into_iter()
        .find(|kind| kind.codes().contains(&code))
}

/// Виртуальный код macOS → `code`.
#[cfg_attr(not(any(target_os = "macos", test)), allow(dead_code))]
pub fn macos_code(keycode: u16) -> Option<&'static str> {
    lookup(tables::MACOS, keycode)
}

/// Скан-код Windows как ключ таблицы: у расширенных — префикс 0xe000.
#[cfg_attr(not(any(target_os = "windows", test)), allow(dead_code))]
pub fn windows_scan_key(scan_code: u32, extended: bool) -> u32 {
    if extended { 0xe000 | scan_code } else { scan_code }
}

/// Клавиша Windows → `code`: по скан-коду, без него — по виртуальному коду.
#[cfg_attr(not(any(target_os = "windows", test)), allow(dead_code))]
pub fn windows_code(scan_code: u32, extended: bool, virtual_key: u32) -> Option<&'static str> {
    let from_scan = if scan_code == 0 {
        None
    } else {
        lookup(tables::WINDOWS_SCAN, windows_scan_key(scan_code, extended))
    };
    from_scan.or_else(|| lookup(tables::WINDOWS_VIRTUAL, virtual_key))
}

/// Клавиша по раскладке US (`KeyboardEvent.key`) → `code`: так сочетание без `code` всё равно
/// сопоставляется физической клавише.
pub fn us_layout_key_to_code(key: &str) -> Option<String> {
    let mut chars = key.chars();
    if let (Some(single), None) = (chars.next(), chars.next()) {
        if let Some(code) = lookup_str(tables::PUNCTUATION, key) {
            return Some(code.to_owned());
        }
        let upper = single.to_ascii_uppercase();
        return match upper {
            'A'..='Z' => Some(format!("Key{upper}")),
            '0'..='9' => Some(format!("Digit{upper}")),
            _ => None,
        };
    }
    if let Some(code) = lookup_str(tables::NAMED, key) {
        return Some(code.to_owned());
    }
    known_code(key).then(|| key.to_owned())
}

fn known_code(code: &str) -> bool {
    tables::MACOS.iter().any(|(_, known)| *known == code)
        || tables::WINDOWS_SCAN.iter().any(|(_, known)| *known == code)
        || tables::WINDOWS_VIRTUAL.iter().any(|(_, known)| *known == code)
}

fn lookup<K: Copy + PartialEq>(table: &'static [(K, &'static str)], key: K) -> Option<&'static str> {
    table.iter().find(|(known, _)| *known == key).map(|(_, code)| *code)
}

fn lookup_str(table: &'static [(&'static str, &'static str)], key: &str) -> Option<&'static str> {
    table.iter().find(|(known, _)| *known == key).map(|(_, code)| *code)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes() {
        assert_eq!(macos_code(0x00), Some("KeyA"));
        assert_eq!(macos_code(0x3a), Some("AltLeft"));
        assert_eq!(windows_code(0x1e, false, 0x41), Some("KeyA"));
        assert_eq!(windows_code(0x1d, true, 0xa3), Some("ControlRight"));
        assert_eq!(windows_code(0, false, 0x0d), Some("Enter"));
        assert_eq!(modifier_kind("MetaRight"), Some(ModifierKind::Meta));
        assert_eq!(modifier_kind("KeyA"), None);
    }

    #[test]
    fn us_layout() {
        assert_eq!(us_layout_key_to_code("v").as_deref(), Some("KeyV"));
        assert_eq!(us_layout_key_to_code("7").as_deref(), Some("Digit7"));
        assert_eq!(us_layout_key_to_code("`").as_deref(), Some("Backquote"));
        assert_eq!(us_layout_key_to_code("Esc").as_deref(), Some("Escape"));
        assert_eq!(us_layout_key_to_code("F13").as_deref(), Some("F13"));
        assert_eq!(us_layout_key_to_code("Ы"), None);
    }
}
