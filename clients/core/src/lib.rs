// SPDX-License-Identifier: AGPL-3.0-or-later
//! Ядро клиента KitsuLAN.
//!
//! - [`gateway`] — шлюз сессии как машина состояний без ввода-вывода: на вход — события сокета,
//!   таймеров и интерфейса, на выход — что открыть, отправить, завести и показать
//!   (`docs/contracts/transport.md`, § 2).
//! - [`channels`] — синхронизация каналов по `pts` (Р19): применить, пропустить повтор, догнать
//!   пропуск.
//! - [`model`] — модель потоков аккаунта и структуры сообществ с версиями (Ш5.3в) поверх
//!   хранилища [`store`]; в браузере — в памяти (Р107).
//! - [`files`] — проверка ответов узла Kitsunebi по адресу файла (Р301, общий код — `kitsunebi-core`).
//! - [`download`] — загрузка большого файла (Р304): планировщик и проверка, без ввода-вывода.
//! - драйвер браузера (`wasm`) — WebSocket, таймеры и `fetch` вокруг машины состояний.

pub mod channels;
pub mod download;
pub mod files;
pub mod gateway;
pub mod model;
pub mod proto;
mod rng;
pub mod store;
pub mod traffic;

#[cfg(target_arch = "wasm32")]
mod wasm;
