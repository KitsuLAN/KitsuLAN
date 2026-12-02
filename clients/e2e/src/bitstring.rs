// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tde2e (tdlib, © Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// td/e2e/BitString.{h,cpp} — в той части, что нужна хешу дерева ключей (запись `store`).
//
// В C++ строка битов делит буфер со строкой-родителем и помнит смещение внутри первого байта.
// Здесь то же самое проще: общий буфер, абсолютное смещение в битах и длина. Сериализация
// зависит только от смещения по модулю 8 и самих битов — она совпадает байт в байт.

use std::sync::Arc;

use crate::error::{Error, Result};
use crate::tl::TlWriter;

#[derive(Clone, Debug)]
pub(crate) struct BitString {
    data: Arc<[u8]>,
    begin: usize,
    len: usize,
}

fn begin_mask(start_bit: usize) -> u8 {
    0xFFu8 >> start_bit
}

fn end_mask(end_bit: usize) -> u8 {
    // end_bit в 1..=7.
    (0xFFu16 << (8 - end_bit)) as u8
}

impl BitString {
    pub(crate) fn from_bytes(bytes: &[u8]) -> BitString {
        BitString {
            data: Arc::from(bytes),
            begin: 0,
            len: bytes.len() * 8,
        }
    }

    pub(crate) fn bit_length(&self) -> usize {
        self.len
    }

    /// Бит `pos` (старший бит байта — первый).
    pub(crate) fn get_bit(&self, pos: usize) -> Result<bool> {
        if pos >= self.len {
            return Err(Error::plain("BitString: bit position out of range"));
        }
        let absolute = self.begin + pos;
        Ok((self.data[absolute / 8] >> (7 - absolute % 8)) & 1 == 1)
    }

    fn bit(&self, pos: usize) -> bool {
        let absolute = self.begin + pos;
        (self.data[absolute / 8] >> (7 - absolute % 8)) & 1 == 1
    }

    /// Длина общего начала (не больше длины более короткой строки).
    pub(crate) fn common_prefix_length(&self, other: &BitString) -> usize {
        let min = self.len.min(other.len);
        (0..min)
            .find(|&i| self.bit(i) != other.bit(i))
            .unwrap_or(min)
    }

    pub(crate) fn substr(&self, pos: usize, length: usize) -> Result<BitString> {
        if pos > self.len {
            return Err(Error::plain("BitString: substring out of range"));
        }
        Ok(BitString {
            data: self.data.clone(),
            begin: self.begin + pos,
            len: length.min(self.len - pos),
        })
    }

    pub(crate) fn suffix(&self, pos: usize) -> Result<BitString> {
        self.substr(pos, usize::MAX)
    }

    /// `store(BitString)`: слово (начальный бит << 16 | конечный бит), затем байты с битами
    /// строки (чужие биты обнулены), затем нули до кратности 4.
    pub(crate) fn store(&self, writer: &mut TlWriter) {
        let begin_bit = self.begin % 8;
        let end = self.begin + self.len;
        let end_bit = end % 8;
        let begin_byte = self.begin.div_ceil(8);
        let end_byte = end / 8;
        writer.store_u32(((begin_bit as u32) << 16) | ((begin_bit + self.len) as u32 & 0xFFFF));

        let mut n = 0usize;
        if begin_byte > end_byte {
            // Строка внутри одного байта, неполного с обеих сторон.
            let mask = begin_mask(begin_bit) & end_mask(end_bit);
            writer.store_u8(self.data[self.begin / 8] & mask);
            n = 1;
        } else {
            if begin_bit != 0 {
                writer.store_u8(self.data[self.begin / 8] & begin_mask(begin_bit));
                n += 1;
            }
            writer.store_raw(&self.data[begin_byte..end_byte]);
            n += end_byte - begin_byte;
            if end_bit != 0 {
                writer.store_u8(self.data[end_byte] & end_mask(end_bit));
                n += 1;
            }
        }
        while !n.is_multiple_of(4) {
            writer.store_u8(0);
            n += 1;
        }
    }
}

impl PartialEq for BitString {
    fn eq(&self, other: &BitString) -> bool {
        self.len == other.len && (0..self.len).all(|i| self.bit(i) == other.bit(i))
    }
}

impl Eq for BitString {}

#[cfg(test)]
mod tests {
    use super::*;

    fn stored(bs: &BitString) -> Vec<u8> {
        let mut writer = TlWriter::new();
        bs.store(&mut writer);
        writer.finish().unwrap()
    }

    #[test]
    fn store_layout() {
        let key = BitString::from_bytes(&[0xAB; 32]);
        // Пустая строка с нулевым смещением — только заголовок.
        assert_eq!(stored(&key.substr(0, 0).unwrap()), vec![0, 0, 0, 0]);
        // Пустая строка внутри байта — заголовок и нулевой байт с выравниванием.
        assert_eq!(
            stored(&key.substr(3, 0).unwrap()),
            vec![3, 0, 3, 0, 0, 0, 0, 0]
        );
        // Биты 3..8 первого байта.
        assert_eq!(
            stored(&key.substr(3, 5).unwrap()),
            vec![8, 0, 3, 0, 0xAB & 0x1F, 0, 0, 0]
        );
        // Биты 1..3 (внутри одного байта).
        assert_eq!(
            stored(&key.substr(1, 2).unwrap()),
            vec![3, 0, 1, 0, 0xAB & 0x60, 0, 0, 0]
        );
        // Вся строка.
        let mut expected = vec![0, 1, 0, 0];
        expected.extend_from_slice(&[0xAB; 32]);
        assert_eq!(stored(&key), expected);
    }

    #[test]
    fn prefix_and_eq() {
        let a = BitString::from_bytes(&[0b1010_0000, 0]);
        let b = BitString::from_bytes(&[0b1011_0000, 0]);
        assert_eq!(a.common_prefix_length(&b), 3);
        assert_eq!(a.substr(0, 3).unwrap(), b.substr(0, 3).unwrap());
        assert_ne!(a.substr(0, 4).unwrap(), b.substr(0, 4).unwrap());
        assert!(a.get_bit(16).is_err());
    }
}
