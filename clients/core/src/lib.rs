// SPDX-License-Identifier: AGPL-3.0-or-later
//! Ядро клиента KitsuLAN.
//!
//! - [`gateway`] — шлюз сессии как машина состояний без ввода-вывода: на вход — события сокета,
//!   таймеров и интерфейса, на выход — что открыть, отправить, завести и показать
//!   (`docs/contracts/transport.md`, § 2).
//! - [`channels`] — синхронизация каналов по `pts` (Р19): применить, пропустить повтор, догнать
//!   пропуск.
//! - драйвер браузера (`wasm`) — WebSocket, таймеры и `fetch` вокруг машины состояний.

pub mod channels;
pub mod gateway;
pub mod proto;
mod rng;

#[cfg(target_arch = "wasm32")]
mod wasm;
