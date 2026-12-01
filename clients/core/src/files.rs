// SPDX-License-Identifier: AGPL-3.0-or-later
//! Файлы Kitsunebi (Р301, Р302, Р303): проверка ответа узла `…/blob/{hex}/verified` и доказательства
//! размера `…/size-proof` по адресу файла — корню его дерева BLAKE3. Код дерева общий с узлом (`kitsunebi-core`). Ответ начинается с размера файла;
//! он должен совпасть с тем, что клиент знает от ядра.
//!
//! Скачивания пока идут без проверки: пользоваться ею начнёт загрузчик с нескольких источников
//! («Б»), а `<img>` в браузере проверять не умеет.

use kitsunebi_core::{size, tree};

/// Проверить ответ на запрос байтов `start..end` файла `root` размера `size`: данные целых групп по
/// 16 КиБ, покрывающих запрос, или причина отказа.
pub fn verify_range(
    root: &[u8],
    size: u64,
    start: u64,
    end: u64,
    encoded: &[u8],
) -> Result<Vec<u8>, String> {
    let root: [u8; 32] = root
        .try_into()
        .map_err(|_| "адрес файла — не 32 байта".to_string())?;
    tree::decode(root, size, start, end, encoded)
}

/// Доказывает ли `proof` (Р303, ответ узла `…/size-proof`), что файл с адресом `root` длиной ровно
/// `size` байтов: размер от источника, которому не доверяют, проверяется одним адресом.
pub fn verify_size(root: &[u8], size: u64, proof: &[u8]) -> bool {
    <[u8; 32]>::try_from(root).is_ok_and(|root| size::verify(root, size, proof))
}

#[cfg(test)]
mod tests {
    use super::*;

    // Ответ, как его собирает узел: размер, затем пары дерева и группы данных по плану.
    fn answer(data: &[u8], start: u64, end: u64) -> ([u8; 32], Vec<u8>) {
        let mut builder = tree::TreeBuilder::new();
        let mut outboard = builder.update(data);
        let (root, tail) = builder.finish();
        outboard.extend(tail);

        let size = data.len() as u64;
        let (_, _, steps) = tree::plan(size, start, end);
        let mut encoded = size.to_le_bytes().to_vec();
        for step in steps {
            match step {
                tree::Step::Parent(at) => {
                    encoded.extend_from_slice(&outboard[at as usize..at as usize + 64])
                }
                tree::Step::Leaf(from, len) => {
                    encoded.extend_from_slice(&data[from as usize..from as usize + len])
                }
            }
        }
        (root, encoded)
    }

    #[test]
    fn a_node_answer_checks_by_the_address_and_a_wrong_byte_does_not() {
        let data: Vec<u8> = (0..200_000u32).map(|i| (i * 7 + i / 13) as u8).collect();
        let (root, mut encoded) = answer(&data, 20_000, 70_000);
        assert_eq!(root, *blake3::hash(&data).as_bytes());

        let part = verify_range(&root, 200_000, 20_000, 70_000, &encoded).unwrap();
        assert_eq!(part, data[16_384..81_920]);

        let last = encoded.len() - 1;
        encoded[last] ^= 1;
        assert!(verify_range(&root, 200_000, 20_000, 70_000, &encoded).is_err());
        assert!(verify_range(&root[..31], 200_000, 20_000, 70_000, &encoded).is_err());
    }

    #[test]
    fn a_size_proof_checks_by_the_address() {
        let data: Vec<u8> = (0..100_000u32).map(|i| (i * 3 + i / 7) as u8).collect();
        let size = data.len() as u64;
        let (root, answer) = answer(&data, size::tail_start(size), size);
        let proof = size::proof_from_answer(root, size, &answer).unwrap();

        assert!(verify_size(&root, size, &proof));
        assert!(!verify_size(&root, size - 1, &proof));
        assert!(!verify_size(&root[..31], size, &proof));
    }
}
