// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/Trie.{h,cpp} — дерево ключ-значение и его хеш (`kv_hash` в доказательстве состояния).
//
// Перенесены пустой узел, лист, внутренний узел, усечённый узел (только хеш), `set`, `get` и хеш.
// Снимки и сетевые доказательства (`serialize_for_snapshot`, `fetch_from_network`,
// `generate_pruned_tree`) звонкам не нужны: у звонка хранилище ключей пустое.

use std::sync::Arc;

use crate::bitstring::BitString;
use crate::crypto::sha256;
use crate::error::{Error, Result};
use crate::tl::TlWriter;

pub(crate) type TrieRef = Arc<TrieNode>;

#[derive(Debug)]
pub(crate) enum TrieData {
    Empty,
    Leaf {
        key_suffix: BitString,
        value: Vec<u8>,
    },
    Inner {
        prefix: BitString,
        left: TrieRef,
        right: TrieRef,
    },
    /// Узел, от которого известен только хеш.
    Pruned,
}

#[derive(Debug)]
pub(crate) struct TrieNode {
    pub(crate) hash: [u8; 32],
    data: TrieData,
}

impl TrieNode {
    fn new(data: TrieData) -> Result<TrieRef> {
        let hash = compute_hash(&data)?;
        Ok(Arc::new(TrieNode { hash, data }))
    }

    /// Пустой узел (в C++ — общий статический; здесь создаётся заново: ядро без глобального
    /// состояния, а хеш — один SHA-256 от четырёх байт).
    pub(crate) fn empty() -> TrieRef {
        Arc::new(TrieNode {
            hash: sha256(&0i32.to_le_bytes()),
            data: TrieData::Empty,
        })
    }

    pub(crate) fn pruned(hash: [u8; 32]) -> TrieRef {
        Arc::new(TrieNode {
            hash,
            data: TrieData::Pruned,
        })
    }

    fn leaf(key_suffix: BitString, value: &[u8]) -> Result<TrieRef> {
        TrieNode::new(TrieData::Leaf {
            key_suffix,
            value: value.to_vec(),
        })
    }

    fn inner(prefix: BitString, left: TrieRef, right: TrieRef) -> Result<TrieRef> {
        TrieNode::new(TrieData::Inner {
            prefix,
            left,
            right,
        })
    }
}

/// `store_for_hash`: тип узла (int32), затем поля; хеш — SHA-256 этой записи.
fn compute_hash(data: &TrieData) -> Result<[u8; 32]> {
    let mut writer = TlWriter::new();
    match data {
        TrieData::Empty => writer.store_i32(0),
        TrieData::Leaf { key_suffix, value } => {
            writer.store_i32(1);
            key_suffix.store(&mut writer);
            writer.store_string(value);
        }
        TrieData::Inner {
            prefix,
            left,
            right,
        } => {
            writer.store_i32(2);
            prefix.store(&mut writer);
            writer.store_raw(&left.hash);
            writer.store_raw(&right.hash);
        }
        TrieData::Pruned => return Err(Error::plain("Cannot hash pruned node")),
    }
    Ok(sha256(&writer.finish()?))
}

fn pruned_error() -> Error {
    // В tde2e усечённый узел подгружается из снимка; без снимка — эта же ошибка.
    Error::plain("Cannot load pruned node")
}

/// `set`: новое дерево с ключом `key` → `value`.
pub(crate) fn set(node: &TrieRef, key: BitString, value: &[u8]) -> Result<TrieRef> {
    match &node.data {
        TrieData::Pruned => Err(pruned_error()),
        TrieData::Empty => TrieNode::leaf(key, value),
        TrieData::Leaf {
            key_suffix,
            value: old_value,
        } => {
            if key == *key_suffix {
                return TrieNode::leaf(key, value);
            }
            let i = key.common_prefix_length(key_suffix);
            let common_prefix = key.substr(0, i)?;
            let bit = key.get_bit(i)?;
            let mut left = TrieNode::leaf(key.suffix(i + 1)?, value)?;
            let mut right = TrieNode::leaf(key_suffix.suffix(i + 1)?, old_value)?;
            if bit {
                core::mem::swap(&mut left, &mut right);
            }
            TrieNode::inner(common_prefix, left, right)
        }
        TrieData::Inner {
            prefix,
            left,
            right,
        } => {
            let i = prefix.common_prefix_length(&key);
            if i < prefix.bit_length() {
                let common_prefix = prefix.substr(0, i)?;
                let remaining_prefix = prefix.suffix(i + 1)?;
                let bit = prefix.get_bit(i)?;
                let mut new_left = TrieNode::inner(remaining_prefix, left.clone(), right.clone())?;
                let mut new_right = TrieNode::leaf(key.suffix(i + 1)?, value)?;
                if bit {
                    core::mem::swap(&mut new_left, &mut new_right);
                }
                TrieNode::inner(common_prefix, new_left, new_right)
            } else {
                let key_bit = key.get_bit(i)?;
                let rest = key.suffix(i + 1)?;
                let (new_left, new_right) = if key_bit {
                    (left.clone(), set(right, rest, value)?)
                } else {
                    (set(left, rest, value)?, right.clone())
                };
                TrieNode::inner(prefix.clone(), new_left, new_right)
            }
        }
    }
}

/// `get`: значение по ключу, пустое — если ключа нет.
pub(crate) fn get(node: &TrieRef, key: &BitString) -> Result<Vec<u8>> {
    match &node.data {
        TrieData::Pruned => Err(pruned_error()),
        TrieData::Empty => Ok(Vec::new()),
        TrieData::Leaf { key_suffix, value } => {
            if key == key_suffix {
                Ok(value.clone())
            } else {
                Ok(Vec::new())
            }
        }
        TrieData::Inner {
            prefix,
            left,
            right,
        } => {
            let prefix_length = prefix.bit_length();
            if key.common_prefix_length(prefix) != prefix_length {
                return Ok(Vec::new());
            }
            let rest = key.suffix(prefix_length + 1)?;
            if key.get_bit(prefix_length)? {
                get(right, &rest)
            } else {
                get(left, &rest)
            }
        }
    }
}

/// `to_key` из Trie.cpp (для тестов): ключ не из 32 байт дополняется нулями до 32.
#[cfg(test)]
pub(crate) fn to_key(key: &[u8]) -> BitString {
    if key.len() == 32 {
        return BitString::from_bytes(key);
    }
    let mut buf = [0u8; 32];
    let n = key.len().min(32);
    buf[..n].copy_from_slice(&key[..n]);
    BitString::from_bytes(&buf)
}

#[cfg(test)]
mod tests {
    use super::*;

    // MerkleTree.Basic из tde2e/test/e2e.cpp (без усечения и сети).
    #[test]
    fn basic() {
        let mut root = TrieNode::empty();
        root = set(&root, to_key(b"apple"), b"fruit").unwrap();
        root = set(&root, to_key(b"application"), b"software").unwrap();
        root = set(&root, to_key(b"banana"), b"fruit").unwrap();
        assert_eq!(get(&root, &to_key(b"apple")).unwrap(), b"fruit");
        assert_eq!(get(&root, &to_key(b"application")).unwrap(), b"software");
        assert_eq!(get(&root, &to_key(b"banana")).unwrap(), b"fruit");
        assert_eq!(get(&root, &to_key(b"cherry")).unwrap(), b"");
    }

    #[test]
    fn hash_is_order_independent() {
        let keys: Vec<[u8; 32]> = (0..20u8).map(|i| sha256(&[i])).collect();
        let mut a = TrieNode::empty();
        for (i, key) in keys.iter().enumerate() {
            a = set(&a, BitString::from_bytes(key), &[i as u8]).unwrap();
        }
        let mut b = TrieNode::empty();
        for (i, key) in keys.iter().enumerate().rev() {
            b = set(&b, BitString::from_bytes(key), &[i as u8]).unwrap();
        }
        assert_eq!(a.hash, b.hash);
        assert!(set(&TrieNode::pruned([1; 32]), to_key(b"x"), b"y").is_err());
    }
}
