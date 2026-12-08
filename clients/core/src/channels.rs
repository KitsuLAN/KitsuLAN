// SPDX-License-Identifier: AGPL-3.0-or-later
//! Синхронизация каналов по `pts` (Р19, `docs/contracts/transport.md` § 2.3).
//!
//! Каждое изменение сообщений канала двигает его `pts` на 1. Событие с `pts == свой + 1`
//! применяется, с `pts <= свой` — уже применено, с `pts > свой + 1` — пропуск: события канала
//! придерживаются, канал догоняется `GetChannelChanges`, затем придержанное применяется по порядку.
//!
//! Догонять есть смысл только канал, история которого уже загружена в интерфейс: у остальных
//! пропуск закрывается сам — интерфейс загрузит свежую историю, когда канал откроют.
//!
//! В пассивном режиме (Р367) загруженный канал вне фокуса, ушедший вперёд по голове, не догоняется
//! сразу, а «отстаёт»: догонка — когда его откроют.
//!
//! Прочитанное канала (`ReadStateUpdated`), пришедшее во время догонки, тоже придерживается и выходит
//! после неё: сервер шлёт его следом за сообщением, и число упоминаний в нём уже учитывает придержанное
//! сообщение — получив сообщение позже, интерфейс прибавил бы упоминание ещё раз.

use std::collections::{BTreeMap, HashMap, HashSet};

use crate::proto::message::{
    ChannelState, GetChannelChangesResponse, get_channel_changes_response,
};

/// Сколько событий канала придерживать во время догонки. Сверх предела придержанное
/// выбрасывается, а догонка после ответа повторяется до выброшенного (Ш-7 разбора larperCord).
pub const HELD_LIMIT: usize = 512;
/// Пауза перед первым повтором неудавшейся догонки; дальше вдвое, до предела.
const RETRY_BASE_MS: u64 = 3_000;
const RETRY_MAX_MS: u64 = 60_000;

/// Что сделать с событием канала.
#[derive(Debug, PartialEq, Eq)]
pub enum Verdict {
    /// Показать сейчас.
    Apply,
    /// Уже применено — отбросить.
    Duplicate,
    /// Придержано до конца догонки; `fetch` — начать её.
    Hold { fetch: Option<Fetch> },
}

/// Запрос догонки: изменения канала после `since_pts`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fetch {
    pub guild_id: u64,
    pub channel_id: u64,
    pub since_pts: u64,
}

/// Итог ответа догонки.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Caught {
    /// Придержанные кадры, которые теперь можно показать, — по порядку.
    pub release: Vec<Vec<u8>>,
    /// Догонка не закончена: изменений больше лимита, придержанное снова с пропуском или
    /// выброшенное сверх предела ещё не покрыто.
    pub fetch: Option<Fetch>,
}

struct Channel {
    guild_id: u64,
    pts: u64,
    /// История канала загружена в интерфейс — пропуски нужно догонять.
    loaded: bool,
    /// Загруженный канал ушёл вперёд, догонка отложена до открытия (Р367).
    behind: bool,
    /// Идёт догонка: новые события канала придерживаются.
    fetching: bool,
    held: BTreeMap<u64, Vec<u8>>,
    /// Прочитанное, пришедшее во время догонки, — по порядку; выходит после неё.
    after: Vec<Vec<u8>>,
    /// До какого `pts` придержанное выбрасывалось сверх предела.
    dropped_upto: u64,
    /// Неудачных запросов догонки подряд.
    failures: u32,
}

impl Channel {
    fn new(guild_id: u64, pts: u64) -> Self {
        Self {
            guild_id,
            pts,
            loaded: false,
            behind: false,
            fetching: false,
            held: BTreeMap::new(),
            after: Vec::new(),
            dropped_upto: 0,
            failures: 0,
        }
    }

    fn fetch(&self, channel_id: u64) -> Fetch {
        Fetch {
            guild_id: self.guild_id,
            channel_id,
            since_pts: self.pts,
        }
    }

    fn hold(&mut self, pts: u64, frame: &[u8]) {
        if self.held.len() >= HELD_LIMIT {
            let last = self.held.last_key_value().map_or(0, |(&pts, _)| pts);
            self.dropped_upto = self.dropped_upto.max(last).max(pts);
            self.held.clear();
        } else {
            self.held.insert(pts, frame.to_vec());
        }
    }

    /// Выпустить придержанное по порядку до первого пропуска.
    fn release(&mut self, channel_id: u64) -> Caught {
        let mut caught = Caught::default();
        while let Some((&pts, _)) = self.held.first_key_value() {
            if pts <= self.pts {
                self.held.pop_first();
            } else if pts == self.pts + 1 {
                if let Some((pts, frame)) = self.held.pop_first() {
                    self.pts = pts;
                    caught.release.push(frame);
                }
            } else {
                break;
            }
        }
        if !self.held.is_empty() || self.dropped_upto > self.pts {
            self.fetching = true;
            caught.fetch = Some(self.fetch(channel_id));
        } else {
            self.dropped_upto = 0;
            caught.release.append(&mut self.after);
        }
        caught
    }

    fn give_up(&mut self) {
        // История в интерфейсе устарела, догнать нельзя: интерфейс загрузит её заново.
        self.fetching = false;
        self.loaded = false;
        self.behind = false;
        self.held.clear();
        self.dropped_upto = 0;
        self.failures = 0;
    }
}

#[derive(Default)]
pub struct Channels {
    map: HashMap<u64, Channel>,
}

impl Channels {
    /// Состояние канала из `Synced`, `GuildCreated`, `ChannelCreated`, `DirectChannelCreated` или
    /// `ChannelHeads`. Загруженный канал, который ушёл вперёд, догоняется, а с `defer` — отстаёт до
    /// открытия (Р367); остальные просто принимают `pts`.
    pub fn on_state(&mut self, state: &ChannelState, defer: bool) -> Option<Fetch> {
        let channel = self
            .map
            .entry(state.channel_id)
            .or_insert_with(|| Channel::new(state.guild_id, state.pts));
        channel.guild_id = state.guild_id;
        if state.pts <= channel.pts || channel.fetching {
            return None;
        }
        if !channel.loaded {
            channel.pts = state.pts;
            None
        } else if defer {
            channel.behind = true;
            None
        } else {
            channel.behind = false;
            channel.fetching = true;
            Some(channel.fetch(state.channel_id))
        }
    }

    /// Канал открыли: отставший догоняется (Р367).
    pub fn open(&mut self, channel_id: u64) -> Option<Fetch> {
        let channel = self.map.get_mut(&channel_id)?;
        if !channel.behind || channel.fetching {
            return None;
        }
        channel.behind = false;
        channel.fetching = true;
        Some(channel.fetch(channel_id))
    }

    /// Новый `Synced` перечисляет все видимые каналы: остальные пропали — их забыть (Ш-8). Прочитанное
    /// в `Synced` свежее придержанного — то больше не нужно.
    pub fn retain(&mut self, visible: &HashSet<u64>) {
        self.map
            .retain(|channel_id, _| visible.contains(channel_id));
        for channel in self.map.values_mut() {
            channel.after.clear();
        }
    }

    /// Прочитанное канала: идёт догонка — придержать до её конца (`true`), иначе — показать.
    pub fn hold_after(&mut self, channel_id: u64, frame: &[u8]) -> bool {
        match self.map.get_mut(&channel_id) {
            Some(channel) if channel.fetching => {
                channel.after.push(frame.to_vec());
                true
            }
            _ => false,
        }
    }

    /// Прочитанное, которое ждало брошенную догонку (`failed` с `permanent`), — показать.
    pub fn take_after(&mut self, channel_id: u64) -> Vec<Vec<u8>> {
        match self.map.get_mut(&channel_id) {
            Some(channel) if !channel.fetching => std::mem::take(&mut channel.after),
            _ => Vec::new(),
        }
    }

    /// Событие сообщений канала с новым `pts`.
    pub fn accept(&mut self, guild_id: u64, channel_id: u64, pts: u64, frame: &[u8]) -> Verdict {
        let channel = self
            .map
            .entry(channel_id)
            .or_insert_with(|| Channel::new(guild_id, pts.saturating_sub(1)));
        if pts <= channel.pts {
            return Verdict::Duplicate;
        }
        if channel.fetching {
            channel.hold(pts, frame);
            return Verdict::Hold { fetch: None };
        }
        if pts == channel.pts + 1 || !channel.loaded {
            channel.pts = pts;
            return Verdict::Apply;
        }
        channel.hold(pts, frame);
        channel.fetching = true;
        Verdict::Hold {
            fetch: Some(channel.fetch(channel_id)),
        }
    }

    /// Интерфейс загрузил историю канала; `pts` — из её ответа (`GetHistoryResponse.state`).
    pub fn history_loaded(&mut self, guild_id: u64, channel_id: u64, pts: u64) {
        let channel = self
            .map
            .entry(channel_id)
            .or_insert_with(|| Channel::new(guild_id, pts));
        channel.loaded = true;
        if !channel.fetching {
            channel.pts = channel.pts.max(pts);
            channel.behind = false;
        }
    }

    /// Ответ догонки. `None` — ответ к каналу уже не относится (удалён или догонка не шла).
    pub fn caught_up(
        &mut self,
        channel_id: u64,
        response: &GetChannelChangesResponse,
    ) -> Option<Caught> {
        let channel = self.map.get_mut(&channel_id)?;
        if !channel.fetching {
            return None;
        }
        channel.failures = 0;
        match &response.result {
            Some(get_channel_changes_response::Result::Changes(changes)) => {
                channel.pts = channel.pts.max(changes.pts);
                if changes.has_more {
                    return Some(Caught {
                        release: Vec::new(),
                        fetch: Some(channel.fetch(channel_id)),
                    });
                }
            }
            // Изменений слишком много: интерфейс начинает канал с присланных последних сообщений.
            Some(get_channel_changes_response::Result::TooLong(too_long)) => {
                channel.pts = too_long.pts
            }
            None => {}
        }
        channel.fetching = false;
        // Догонка дошла до головы сервера — отставание снято (Р367).
        channel.behind = false;
        Some(channel.release(channel_id))
    }

    /// Запрос догонки не удался. `permanent` — ответ, который повтором не исправить (нет доступа,
    /// канала больше нет): догонка бросается. Иначе — пауза до повтора, по нарастающей.
    pub fn failed(&mut self, channel_id: u64, permanent: bool) -> Option<u64> {
        let channel = self.map.get_mut(&channel_id)?;
        if !channel.fetching {
            return None;
        }
        if permanent {
            channel.give_up();
            return None;
        }
        let delay = (RETRY_BASE_MS << channel.failures.min(5)).min(RETRY_MAX_MS);
        channel.failures = channel.failures.saturating_add(1);
        Some(delay)
    }

    /// Повторить догонку после паузы.
    pub fn retry(&self, channel_id: u64) -> Option<Fetch> {
        let channel = self.map.get(&channel_id)?;
        channel.fetching.then(|| channel.fetch(channel_id))
    }

    pub fn remove(&mut self, channel_id: u64) {
        self.map.remove(&channel_id);
    }

    pub fn remove_guild(&mut self, guild_id: u64) {
        self.map.retain(|_, channel| channel.guild_id != guild_id);
    }

    pub fn guild_of(&self, channel_id: u64) -> Option<u64> {
        self.map.get(&channel_id).map(|channel| channel.guild_id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::message::{ChannelChanges, ChannelTooLong};

    fn state(channel_id: u64, pts: u64) -> ChannelState {
        ChannelState {
            guild_id: 1,
            channel_id,
            pts,
            last_message_id: 0,
        }
    }

    fn changes(pts: u64, has_more: bool) -> GetChannelChangesResponse {
        GetChannelChangesResponse {
            result: Some(get_channel_changes_response::Result::Changes(
                ChannelChanges {
                    pts,
                    has_more,
                    ..Default::default()
                },
            )),
        }
    }

    fn fetch(since_pts: u64) -> Option<Fetch> {
        Some(Fetch {
            guild_id: 1,
            channel_id: 10,
            since_pts,
        })
    }

    fn loaded(pts: u64) -> Channels {
        let mut channels = Channels::default();
        channels.on_state(&state(10, pts), false);
        channels.history_loaded(1, 10, pts);
        channels
    }

    #[test]
    fn applies_in_order_and_drops_repeats() {
        let mut channels = Channels::default();
        channels.on_state(&state(10, 5), false);
        assert_eq!(channels.accept(1, 10, 6, b"a"), Verdict::Apply);
        assert_eq!(channels.accept(1, 10, 6, b"a"), Verdict::Duplicate);
        assert_eq!(channels.accept(1, 10, 3, b"old"), Verdict::Duplicate);
        assert_eq!(channels.accept(1, 10, 7, b"b"), Verdict::Apply);
    }

    #[test]
    fn read_state_waits_for_the_whole_catch_up() {
        let mut channels = loaded(5);
        // Догонки нет — прочитанное сразу.
        assert!(!channels.hold_after(10, b"r0"));
        assert_eq!(
            channels.accept(1, 10, 8, b"8"),
            Verdict::Hold { fetch: fetch(5) }
        );
        assert!(channels.hold_after(10, b"r1"));
        // Порция не последняя — ждёт дальше.
        let caught = channels.caught_up(10, &changes(6, true)).unwrap();
        assert!(caught.release.is_empty());
        assert!(channels.hold_after(10, b"r2"));
        // Догнали: придержанное сообщение, за ним прочитанное по порядку.
        let caught = channels.caught_up(10, &changes(7, false)).unwrap();
        assert_eq!(
            caught.release,
            vec![b"8".to_vec(), b"r1".to_vec(), b"r2".to_vec()]
        );
        assert!(!channels.hold_after(10, b"r3"));
    }

    #[test]
    fn read_state_of_abandoned_catch_up_goes_out_and_synced_supersedes_it() {
        let mut channels = loaded(5);
        channels.accept(1, 10, 8, b"8");
        channels.hold_after(10, b"r1");
        // Пока догонка жива, прочитанное не отдаётся.
        assert!(channels.take_after(10).is_empty());
        assert_eq!(channels.failed(10, true), None);
        assert_eq!(channels.take_after(10), vec![b"r1".to_vec()]);

        let mut channels = loaded(5);
        channels.accept(1, 10, 8, b"8");
        channels.hold_after(10, b"r1");
        channels.retain(&HashSet::from([10]));
        let caught = channels.caught_up(10, &changes(7, false)).unwrap();
        assert_eq!(caught.release, vec![b"8".to_vec()]);
    }

    #[test]
    fn gap_in_unloaded_channel_is_not_fetched() {
        let mut channels = Channels::default();
        channels.on_state(&state(10, 5), false);
        assert_eq!(channels.accept(1, 10, 9, b"x"), Verdict::Apply);
        assert_eq!(channels.accept(1, 10, 10, b"y"), Verdict::Apply);
    }

    #[test]
    fn gap_in_loaded_channel_is_held_and_fetched() {
        let mut channels = loaded(5);
        assert_eq!(
            channels.accept(1, 10, 8, b"8"),
            Verdict::Hold { fetch: fetch(5) }
        );
        assert_eq!(
            channels.accept(1, 10, 9, b"9"),
            Verdict::Hold { fetch: None }
        );
        // Догонка закрыла 6 и 7: придержанные 8 и 9 выходят по порядку.
        let caught = channels.caught_up(10, &changes(7, false)).unwrap();
        assert_eq!(
            caught,
            Caught {
                release: vec![b"8".to_vec(), b"9".to_vec()],
                fetch: None
            }
        );
        assert_eq!(channels.accept(1, 10, 10, b"10"), Verdict::Apply);
    }

    #[test]
    fn paged_catch_up_drops_held_already_covered() {
        let mut channels = loaded(1);
        assert!(matches!(
            channels.accept(1, 10, 5, b"5"),
            Verdict::Hold { fetch: Some(_) }
        ));
        let more = channels.caught_up(10, &changes(3, true)).unwrap();
        assert_eq!(more.fetch, fetch(3));
        assert!(more.release.is_empty());
        // Вторая порция уже включает 5: придержанное отбрасывается как применённое.
        let done = channels.caught_up(10, &changes(5, false)).unwrap();
        assert_eq!(done, Caught::default());
    }

    #[test]
    fn too_long_channel_restarts() {
        let mut channels = loaded(1);
        channels.accept(1, 10, 900, b"900");
        channels.accept(1, 10, 902, b"902");
        let response = GetChannelChangesResponse {
            result: Some(get_channel_changes_response::Result::TooLong(
                ChannelTooLong {
                    pts: 899,
                    ..Default::default()
                },
            )),
        };
        let caught = channels.caught_up(10, &response).unwrap();
        // 900 выходит, перед 902 снова пропуск — новая догонка с 900.
        assert_eq!(caught.release, vec![b"900".to_vec()]);
        assert_eq!(caught.fetch, fetch(900));
    }

    #[test]
    fn loaded_channel_catches_up_after_new_ready() {
        let mut channels = loaded(5);
        assert_eq!(channels.on_state(&state(10, 9), false), fetch(5));
        assert_eq!(channels.on_state(&state(11, 3), false), None);
    }

    #[test]
    fn behind_channel_catches_up_when_opened() {
        let mut channels = loaded(5);
        // Пассивный режим (Р367): вне фокуса загруженный канал отстаёт без запроса, незагруженный
        // просто принимает голову.
        assert_eq!(channels.on_state(&state(10, 9), true), None);
        assert_eq!(channels.on_state(&state(11, 3), true), None);
        assert_eq!(channels.open(11), None);
        assert_eq!(channels.open(10), fetch(5));
        // Догонка идёт — второе открытие не запрос; после неё канал не отстаёт.
        assert_eq!(channels.open(10), None);
        channels.caught_up(10, &changes(9, false)).unwrap();
        assert_eq!(channels.open(10), None);
        assert_eq!(channels.accept(1, 10, 10, b"10"), Verdict::Apply);
    }

    #[test]
    fn fresh_history_or_gap_clears_behind() {
        let mut channels = loaded(5);
        channels.on_state(&state(10, 9), true);
        channels.history_loaded(1, 10, 9);
        assert_eq!(channels.open(10), None);

        // Сообщение целиком в отставший канал — пропуск, догонка сразу; открытие её не повторяет.
        channels.on_state(&state(10, 12), true);
        assert_eq!(
            channels.accept(1, 10, 14, b"14"),
            Verdict::Hold { fetch: fetch(9) }
        );
        assert_eq!(channels.open(10), None);
        channels.caught_up(10, &changes(13, false)).unwrap();
        assert_eq!(channels.open(10), None);
    }

    #[test]
    fn deleted_channel_is_forgotten() {
        let mut channels = loaded(5);
        channels.accept(1, 10, 8, b"8");
        channels.remove(10);
        assert_eq!(channels.caught_up(10, &changes(7, false)), None);
        assert_eq!(channels.retry(10), None);
    }

    #[test]
    fn channels_missing_from_ready_are_forgotten() {
        let mut channels = loaded(5);
        channels.on_state(&state(11, 1), false);
        channels.retain(&HashSet::from([11]));
        assert_eq!(channels.guild_of(10), None);
        assert_eq!(channels.guild_of(11), Some(1));
    }

    #[test]
    fn held_overflow_is_dropped_and_fetched_again() {
        let mut channels = loaded(0);
        // Пропуск на 1, дальше — больше предела придержанного.
        for pts in 2..=(HELD_LIMIT as u64 + 2) {
            channels.accept(1, 10, pts, b"x");
        }
        // Догонка дошла до 1: выброшенное ещё не покрыто — догнать ещё раз.
        let caught = channels.caught_up(10, &changes(1, false)).unwrap();
        assert!(caught.release.is_empty());
        assert_eq!(caught.fetch, fetch(1));
        let last = HELD_LIMIT as u64 + 2;
        assert_eq!(
            channels.caught_up(10, &changes(last, false)).unwrap(),
            Caught::default()
        );
        assert_eq!(channels.accept(1, 10, last + 1, b"next"), Verdict::Apply);
    }

    #[test]
    fn failed_catch_up_backs_off_and_gives_up_on_permanent_errors() {
        let mut channels = loaded(5);
        channels.accept(1, 10, 9, b"9");
        assert_eq!(channels.failed(10, false), Some(3_000));
        assert_eq!(channels.failed(10, false), Some(6_000));
        assert_eq!(channels.retry(10), fetch(5));
        assert_eq!(channels.failed(10, true), None);
        assert_eq!(channels.retry(10), None);
        // Канал больше не загружен: следующий пропуск применяется без догонки.
        assert_eq!(channels.accept(1, 10, 12, b"12"), Verdict::Apply);
    }
}
