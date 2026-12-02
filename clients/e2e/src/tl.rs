// SPDX-License-Identifier: AGPL-3.0-or-later
// Перенос tdlib (© Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0):
// tdutils/td/utils/tl_storers.h, tl_parsers.h, tl_helpers.h, td/tl/tl_object_parse.h — двоичный
// формат TL в той части, что нужна tde2e: int32/int64 little-endian, int256/int512 как сырые байты,
// строки с выравниванием по 4, голые векторы (только число элементов, без 0x1cb5c415).

use crate::error::{Error, Result};

/// Запись TL (`TlStorerUnsafe` поверх растущего буфера). Строку длиннее 2^32 байт или вектор
/// длиннее `i32::MAX` tdlib записать не может (`LOG(FATAL)`/`narrow_cast`); здесь это ошибка,
/// которую возвращает `finish`.
#[derive(Default)]
pub(crate) struct TlWriter {
    buf: Vec<u8>,
    too_big: bool,
}

impl TlWriter {
    pub(crate) fn new() -> TlWriter {
        TlWriter::default()
    }

    pub(crate) fn store_i32(&mut self, value: i32) {
        self.buf.extend_from_slice(&value.to_le_bytes());
    }

    pub(crate) fn store_u32(&mut self, value: u32) {
        self.buf.extend_from_slice(&value.to_le_bytes());
    }

    pub(crate) fn store_i64(&mut self, value: i64) {
        self.buf.extend_from_slice(&value.to_le_bytes());
    }

    /// `store_slice` / `store_binary(UInt)`: байты как есть.
    pub(crate) fn store_raw(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    pub(crate) fn store_u8(&mut self, value: u8) {
        self.buf.push(value);
    }

    /// Число элементов голого вектора (`narrow_cast<int32>(size)`).
    pub(crate) fn store_vector_len(&mut self, len: usize) {
        match i32::try_from(len) {
            Ok(len) => self.store_i32(len),
            Err(_) => self.too_big = true,
        }
    }

    /// `store_string`: длина (1, 4 или 8 байт), данные, нули до кратности 4.
    pub(crate) fn store_string(&mut self, bytes: &[u8]) {
        let len = bytes.len();
        let header_len = if len < 254 {
            self.buf.push(len as u8);
            1
        } else if len < (1 << 24) {
            self.buf.push(254);
            self.buf.push((len & 255) as u8);
            self.buf.push(((len >> 8) & 255) as u8);
            self.buf.push((len >> 16) as u8);
            4
        } else if (len as u64) < (1u64 << 32) {
            self.buf.push(255);
            self.buf.push((len & 255) as u8);
            self.buf.push(((len >> 8) & 255) as u8);
            self.buf.push(((len >> 16) & 255) as u8);
            self.buf.push(((len >> 24) & 255) as u8);
            self.buf.extend_from_slice(&[0, 0, 0]);
            8
        } else {
            self.too_big = true;
            return;
        };
        self.buf.extend_from_slice(bytes);
        let total = header_len + len;
        let pad = (4 - total % 4) % 4;
        self.buf.extend(core::iter::repeat_n(0u8, pad));
    }

    pub(crate) fn finish(self) -> Result<Vec<u8>> {
        if self.too_big {
            return Err(Error::plain("Object is too big to be stored"));
        }
        Ok(self.buf)
    }
}

/// Чтение TL (`td::TlParser`). Первая ошибка прерывает разбор; текст — как в tdutils.
pub(crate) struct TlReader<'a> {
    data: &'a [u8],
    pos: usize,
}

fn not_enough() -> Error {
    Error::plain("Not enough data to read")
}

impl<'a> TlReader<'a> {
    pub(crate) fn new(data: &'a [u8]) -> TlReader<'a> {
        TlReader { data, pos: 0 }
    }

    pub(crate) fn left_len(&self) -> usize {
        self.data.len() - self.pos
    }

    pub(crate) fn consumed(&self) -> usize {
        self.pos
    }

    /// `fetch_string_raw(size)`.
    pub(crate) fn fetch_raw(&mut self, size: usize) -> Result<&'a [u8]> {
        if self.left_len() < size {
            return Err(not_enough());
        }
        let out = &self.data[self.pos..self.pos + size];
        self.pos += size;
        Ok(out)
    }

    fn fetch_array<const N: usize>(&mut self) -> Result<[u8; N]> {
        let bytes = self.fetch_raw(N)?;
        let mut out = [0u8; N];
        out.copy_from_slice(bytes);
        Ok(out)
    }

    pub(crate) fn fetch_i32(&mut self) -> Result<i32> {
        Ok(i32::from_le_bytes(self.fetch_array()?))
    }

    pub(crate) fn fetch_u32(&mut self) -> Result<u32> {
        Ok(u32::from_le_bytes(self.fetch_array()?))
    }

    pub(crate) fn fetch_i64(&mut self) -> Result<i64> {
        Ok(i64::from_le_bytes(self.fetch_array()?))
    }

    pub(crate) fn fetch_u256(&mut self) -> Result<[u8; 32]> {
        self.fetch_array()
    }

    pub(crate) fn fetch_u512(&mut self) -> Result<[u8; 64]> {
        self.fetch_array()
    }

    /// Поле `#` (флаги): отрицательное значение — ошибка, как в сгенерированном коде.
    pub(crate) fn fetch_flags(&mut self) -> Result<i32> {
        let flags = self.fetch_i32()?;
        if flags < 0 {
            return Err(Error::plain("Variable of type # can't be negative"));
        }
        Ok(flags)
    }

    /// `TlFetchBoxed`: проверка номера конструктора.
    pub(crate) fn expect_constructor(&mut self, id: i32) -> Result<()> {
        let found = self.fetch_i32()?;
        if found != id {
            return Err(Error::plain(format!(
                "Wrong constructor {found} found instead of {id}"
            )));
        }
        Ok(())
    }

    /// Число элементов голого вектора; как `TlFetchVector`, отвергает число больше остатка байт.
    pub(crate) fn fetch_vector_len(&mut self) -> Result<usize> {
        let count = self.fetch_u32()? as usize;
        if self.left_len() < count {
            return Err(Error::plain("Wrong vector length"));
        }
        Ok(count)
    }

    /// `fetch_string`: те же три формы длины, что у `store_string`; содержимое выравнивания не
    /// проверяется, как в tdutils.
    pub(crate) fn fetch_string(&mut self) -> Result<&'a [u8]> {
        if self.left_len() < 4 {
            return Err(not_enough());
        }
        let start = self.pos;
        let first = self.data[start];
        let (len, begin, header) = if first < 254 {
            (first as usize, start + 1, 4usize)
        } else if first == 254 {
            let len = self.data[start + 1] as usize
                | (self.data[start + 2] as usize) << 8
                | (self.data[start + 3] as usize) << 16;
            (len, start + 4, 4usize)
        } else {
            if self.left_len() < 8 {
                return Err(not_enough());
            }
            let mut len: u64 = 0;
            for i in 0..7 {
                len |= (self.data[start + 1 + i] as u64) << (8 * i);
            }
            let len = usize::try_from(len)
                .ok()
                .filter(|len| *len <= usize::MAX - 3)
                .ok_or_else(|| Error::plain("Too big string found"))?;
            (len, start + 8, 8usize)
        };
        // Для короткой формы tdutils берёт (len >> 2) << 2 байт после первых четырёх.
        let aligned = if first < 254 {
            (len >> 2) << 2
        } else {
            len.checked_add(3).ok_or_else(not_enough)? & !3
        };
        if self.left_len() - header < aligned {
            return Err(not_enough());
        }
        self.pos = start + header + aligned;
        Ok(&self.data[begin..begin + len])
    }

    /// `fetch_end`: лишние байты — ошибка.
    pub(crate) fn fetch_end(&self) -> Result<()> {
        if self.left_len() != 0 {
            return Err(Error::plain("Too much data to fetch"));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn string_roundtrip_all_forms() {
        for len in [0usize, 1, 2, 3, 4, 5, 252, 253, 254, 255, 1000, 70_000] {
            let data: Vec<u8> = (0..len).map(|i| i as u8).collect();
            let mut writer = TlWriter::new();
            writer.store_string(&data);
            let buf = writer.finish().unwrap();
            assert_eq!(buf.len() % 4, 0);
            let mut reader = TlReader::new(&buf);
            assert_eq!(reader.fetch_string().unwrap(), &data[..]);
            reader.fetch_end().unwrap();
        }
    }

    #[test]
    fn truncated_string_is_error() {
        let mut writer = TlWriter::new();
        writer.store_string(&[7u8; 300]);
        let buf = writer.finish().unwrap();
        for cut in 0..buf.len() {
            let mut reader = TlReader::new(&buf[..cut]);
            assert!(reader.fetch_string().is_err());
        }
    }
}
