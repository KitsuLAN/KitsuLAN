// SPDX-License-Identifier: AGPL-3.0-or-later
//! Трафик шлюза по видам кадров (Р367): сколько кадров и байтов пришло и ушло с запуска шлюза.
//!
//! Вид — номер поля `kind` в `ServerFrame` или `ClientFrame`, у события — ещё номер вида в `Event`;
//! имена по номерам даёт схема у того, кто показывает. Вид читается по ключам Protobuf, без разбора
//! кадра целиком: счёт идёт по каждому кадру, в том числе по тем, что шлюз потом отбросит.
//!
//! Счёт — в массивах по номеру вида, а не в словаре: сборка WASM упирается в бюджет (Р122).

/// Номер `ServerFrame.kind.event`.
const SERVER_FRAME_EVENT: u32 = 8;
/// Номеров видов кадра и вида события — с запасом на рост контракта; сверяет тест по `gateway.proto`.
const FRAME_KINDS: usize = 16;
const EVENT_KINDS: usize = 128;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Direction {
    /// Кадры сервера (`ServerFrame`).
    In,
    /// Кадры клиента (`ClientFrame`).
    Out,
}

/// Вид кадра: номер поля `kind` кадра и у события — номер вида события, у прочих 0. Кадр, вид
/// которого не прочитался, — оба номера 0.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct FrameKind {
    pub frame: u32,
    pub event: u32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Tally {
    pub frames: u64,
    pub bytes: u64,
}

const ZERO: Tally = Tally {
    frames: 0,
    bytes: 0,
};

#[derive(Debug)]
pub struct Traffic {
    /// Кадры сервера, кроме событий, — по номеру вида кадра.
    received: [Tally; FRAME_KINDS],
    /// События — по номеру вида события.
    events: [Tally; EVENT_KINDS],
    /// Кадры клиента — по номеру вида кадра.
    sent: [Tally; FRAME_KINDS],
}

impl Default for Traffic {
    fn default() -> Self {
        Self {
            received: [ZERO; FRAME_KINDS],
            events: [ZERO; EVENT_KINDS],
            sent: [ZERO; FRAME_KINDS],
        }
    }
}

impl Traffic {
    /// Кадр сервера — по основному сокету или по запасному.
    pub fn received(&mut self, frame: &[u8]) {
        let tally = match kind_field(frame) {
            Some((SERVER_FRAME_EVENT, event)) => {
                let kind = kind_field(event).map_or(0, |(field, _)| field);
                &mut self.events[index(kind, EVENT_KINDS)]
            }
            Some((field, _)) => &mut self.received[index(field, FRAME_KINDS)],
            None => &mut self.received[0],
        };
        add(tally, frame.len());
    }

    /// Кадр клиента, который шлюз отдал драйверу на отправку.
    pub fn sent(&mut self, frame: &[u8]) {
        let kind = kind_field(frame).map_or(0, |(field, _)| field);
        add(&mut self.sent[index(kind, FRAME_KINDS)], frame.len());
    }

    /// Счёт по направлению и виду — только виды, у которых были кадры: кадры сервера, события, кадры
    /// клиента, внутри — по номерам.
    pub fn tallies(&self) -> impl Iterator<Item = (Direction, FrameKind, Tally)> + '_ {
        let received = self.received.iter().enumerate().map(|(frame, &tally)| {
            let kind = FrameKind {
                frame: frame as u32,
                event: 0,
            };
            (Direction::In, kind, tally)
        });
        let events = self.events.iter().enumerate().map(|(event, &tally)| {
            let kind = FrameKind {
                frame: SERVER_FRAME_EVENT,
                event: event as u32,
            };
            (Direction::In, kind, tally)
        });
        let sent = self.sent.iter().enumerate().map(|(frame, &tally)| {
            let kind = FrameKind {
                frame: frame as u32,
                event: 0,
            };
            (Direction::Out, kind, tally)
        });
        received
            .chain(events)
            .chain(sent)
            .filter(|(_, _, tally)| tally.frames != 0)
    }
}

/// Номер вида за пределами счётчика — в «не разобрался» (0).
fn index(field: u32, len: usize) -> usize {
    let field = field as usize;
    if field < len { field } else { 0 }
}

fn add(tally: &mut Tally, bytes: usize) {
    tally.frames += 1;
    tally.bytes += bytes as u64;
}

/// Первое поле-сообщение: у `ServerFrame`, `ClientFrame` и `Event` это `oneof kind` — прочие поля там
/// числа. Номер поля и его байты.
fn kind_field(mut buf: &[u8]) -> Option<(u32, &[u8])> {
    while !buf.is_empty() {
        let key = varint(&mut buf)?;
        let field = u32::try_from(key >> 3).ok()?;
        match key & 7 {
            0 => {
                varint(&mut buf)?;
            }
            1 => buf = buf.get(8..)?,
            5 => buf = buf.get(4..)?,
            2 => {
                let len = usize::try_from(varint(&mut buf)?).ok()?;
                return Some((field, buf.get(..len)?));
            }
            _ => return None,
        }
    }
    None
}

fn varint(buf: &mut &[u8]) -> Option<u64> {
    let mut value = 0u64;
    for shift in (0..64).step_by(7) {
        let (&byte, rest) = buf.split_first()?;
        *buf = rest;
        value |= u64::from(byte & 0x7f) << shift;
        if byte < 0x80 {
            return Some(value);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Наибольший номер поля в сообщении `name` из `gateway.proto`.
    fn max_field(name: &str) -> usize {
        let proto = include_str!("../../../proto/kitsulan/gateway/v1/gateway.proto");
        let body = proto
            .split(&format!("\nmessage {name} {{\n"))
            .nth(1)
            .and_then(|rest| rest.split("\n}\n").next())
            .expect("сообщение в схеме");
        body.lines()
            .filter_map(|line| {
                let (_, number) = line.trim().strip_suffix(';')?.rsplit_once(" = ")?;
                number.parse().ok()
            })
            .max()
            .expect("поля")
    }

    #[test]
    fn counters_cover_every_kind_of_the_contract() {
        assert!(max_field("ServerFrame") < FRAME_KINDS);
        assert!(max_field("ClientFrame") < FRAME_KINDS);
        assert!(max_field("Event") < EVENT_KINDS);
        // Схема прочитана: в ней уже не меньше этого.
        assert!(max_field("Event") >= 53);
    }

    #[test]
    fn kind_is_read_past_numbers_and_from_truncated_frames_is_not() {
        // `seq = 300` (варинт в два байта), затем `kind` № 4 длиной 1.
        assert_eq!(
            kind_field(&[0x08, 0xac, 0x02, 0x22, 0x01, 0x00]),
            Some((4, &[0x00][..]))
        );
        assert_eq!(kind_field(&[0x22, 0x05, 0x00]), None);
        assert_eq!(kind_field(&[0x08, 0xff]), None);
        assert_eq!(kind_field(&[]), None);
    }
}
