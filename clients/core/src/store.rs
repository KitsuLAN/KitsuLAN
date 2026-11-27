// SPDX-License-Identifier: AGPL-3.0-or-later
//! Хранилище модели ядра (Р103, Р107): узкий интерфейс упорядоченного «ключ — значение».
//!
//! Ключи — байты в нужном порядке (вид, затем id в big-endian), значения — сообщения контракта в
//! prost. Модель пишет только атомарными пачками, без открытых транзакций: так интерфейс ложится и на
//! память, и на SQLite нативного клиента (Ш5.5). В браузере модель живёт в памяти (Р107).

use std::collections::BTreeMap;

/// Изменения одной пачки — применяются целиком.
#[derive(Debug, Default)]
pub struct Batch(Vec<Op>);

#[derive(Debug)]
enum Op {
    Put(Vec<u8>, Vec<u8>),
    Delete(Vec<u8>),
    DeletePrefix(Vec<u8>),
}

impl Batch {
    pub fn put(&mut self, key: Vec<u8>, value: Vec<u8>) {
        self.0.push(Op::Put(key, value));
    }

    pub fn delete(&mut self, key: Vec<u8>) {
        self.0.push(Op::Delete(key));
    }

    pub fn delete_prefix(&mut self, prefix: Vec<u8>) {
        self.0.push(Op::DeletePrefix(prefix));
    }
}

/// Хранилище модели.
pub trait Store {
    fn get(&self, key: &[u8]) -> Option<Vec<u8>>;
    /// Все пары с ключом, начинающимся на `prefix`, по порядку ключей.
    fn scan(&self, prefix: &[u8]) -> Vec<(Vec<u8>, Vec<u8>)>;
    fn apply(&mut self, batch: Batch);
}

/// Хранилище в памяти: модель браузера (Р107) и тестов.
#[derive(Debug, Default)]
pub struct MemoryStore(BTreeMap<Vec<u8>, Vec<u8>>);

impl Store for MemoryStore {
    fn get(&self, key: &[u8]) -> Option<Vec<u8>> {
        self.0.get(key).cloned()
    }

    fn scan(&self, prefix: &[u8]) -> Vec<(Vec<u8>, Vec<u8>)> {
        self.0
            .range(prefix.to_vec()..)
            .take_while(|(key, _)| key.starts_with(prefix))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect()
    }

    fn apply(&mut self, batch: Batch) {
        for op in batch.0 {
            match op {
                Op::Put(key, value) => {
                    self.0.insert(key, value);
                }
                Op::Delete(key) => {
                    self.0.remove(&key);
                }
                Op::DeletePrefix(prefix) => self.0.retain(|key, _| !key.starts_with(&prefix)),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn batch_applies_in_order_and_scan_keeps_key_order() {
        let mut store = MemoryStore::default();
        let mut batch = Batch::default();
        batch.put(b"g/2".to_vec(), b"b".to_vec());
        batch.put(b"g/1".to_vec(), b"a".to_vec());
        batch.put(b"u/1".to_vec(), b"u".to_vec());
        store.apply(batch);

        let keys: Vec<_> = store.scan(b"g/").into_iter().map(|(key, _)| key).collect();
        assert_eq!(keys, vec![b"g/1".to_vec(), b"g/2".to_vec()]);

        let mut batch = Batch::default();
        batch.delete_prefix(b"g/".to_vec());
        batch.put(b"g/3".to_vec(), b"c".to_vec());
        store.apply(batch);
        assert_eq!(store.scan(b"g/").len(), 1);
        assert_eq!(store.get(b"u/1"), Some(b"u".to_vec()));
    }
}
