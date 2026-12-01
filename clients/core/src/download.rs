// SPDX-License-Identifier: AGPL-3.0-or-later
//! Загрузка большого файла (Р304) — машина без ввода-вывода для воркера загрузок: планировщик
//! `kitsunebi-core::fetch` и потоковая проверка каждого ответа узла по адресу файла. Сеть и запись
//! (OPFS в браузере) делает драйвер — воркер `DownloadWorker.ts`; данные отдаются ему только
//! проверенными.
//!
//! Шаг для драйвера — байтовый диапазон: `Request` — запросить `…/verified` с `Range: bytes=start-
//! (end − 1)` у источника. Байты ответа подаются в `receive` по мере прихода: он отдаёт проверенные
//! группы с их смещениями, и планировщик видит ход каждые 16 КиБ — сторож не рвёт медленный, но
//! живой запрос. Конец ответа — `end`. Новый `Request` тому же источнику заменяет прежний: драйвер
//! обрывает старый запрос и его байты больше не подаёт. Карта проверенных групп (`snapshot`)
//! сохраняется драйвером: по ней загрузка продолжается после перезагрузки.

use kitsunebi_core::fetch::{Action, Config, Fault, Fetch, SourceId};
use kitsunebi_core::tree::{self, Decoder, Piece};

const GROUP: u64 = tree::GROUP as u64;

/// Что сделать драйверу.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Step {
    /// Запросить у источника байты `start..end` (`end` не включительно) — группы `first..last`.
    Request {
        source: SourceId,
        start: u64,
        end: u64,
    },
    /// Источнику хватит байтов до `end`: остальное взял другой.
    Shorten {
        source: SourceId,
        end: u64,
    },
    Done,
    GiveUp,
}

/// Почему запрос не удался — со слов драйвера.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Failure {
    /// Связь оборвалась, ответ кончился раньше, узел ответил ошибкой.
    Broken,
    /// Узел занят и просит зайти через `retry_after_ms` (собирает копию из роя).
    Busy { retry_after_ms: u64 },
    /// Узел отказал насовсем: файла нет или нет доступа.
    Refused,
}

pub struct Download {
    root: [u8; 32],
    size: u64,
    fetch: Fetch,
    /// Разбор ответа на текущий запрос каждого источника.
    answers: Vec<(SourceId, Decoder)>,
}

impl Download {
    /// Загрузка файла с адресом `root` размера `size`; `snapshot` — карта из прошлого раза.
    pub fn new(
        root: &[u8],
        size: u64,
        snapshot: Option<&[u8]>,
        now: u64,
    ) -> Result<Download, String> {
        let root: [u8; 32] = root
            .try_into()
            .map_err(|_| "адрес файла — не 32 байта".to_string())?;
        Ok(Download {
            root,
            size,
            fetch: Fetch::new(size, Config::default(), snapshot, now),
            answers: Vec::new(),
        })
    }

    pub fn size(&self) -> u64 {
        self.size
    }

    pub fn verified_bytes(&self) -> u64 {
        self.fetch.verified_bytes()
    }

    pub fn snapshot(&self) -> Vec<u8> {
        self.fetch.snapshot()
    }

    pub fn add_source(&mut self, source: SourceId, now: u64) {
        self.fetch.add_source(source, now);
    }

    pub fn tick(&mut self, now: u64) {
        self.fetch.tick(now);
    }

    pub fn poll(&mut self) -> Vec<Step> {
        let size = self.size;
        let actions = self.fetch.poll();
        actions
            .into_iter()
            .map(|action| match action {
                Action::Request { source, first, end } => {
                    let (start, end) = (first * GROUP, (end * GROUP).min(size));
                    self.forget(source);
                    self.answers
                        .push((source, Decoder::new(self.root, size, start, end)));
                    Step::Request { source, start, end }
                }
                Action::Shorten { source, end } => Step::Shorten {
                    source,
                    end: (end * GROUP).min(size),
                },
                Action::Done => Step::Done,
                Action::GiveUp => Step::GiveUp,
            })
            .collect()
    }

    /// Ещё байты ответа источника: проверенные группы — записать с их смещений. Байты не те —
    /// запрос закрыт, источник остывает, а `Err` говорит почему: драйверу оборвать запрос.
    pub fn receive(
        &mut self,
        source: SourceId,
        bytes: &[u8],
        now: u64,
    ) -> Result<Vec<Piece>, String> {
        let Some((_, decoder)) = self.answers.iter_mut().find(|(id, _)| *id == source) else {
            return Err("у источника нет запроса".into());
        };
        match decoder.push(bytes) {
            Ok(pieces) => {
                for piece in &pieces {
                    let first = piece.offset / GROUP;
                    let end = (piece.offset + piece.data.len() as u64).div_ceil(GROUP);
                    self.fetch.verified(source, first, end, now);
                }
                Ok(pieces)
            }
            Err(reason) => {
                self.forget(source);
                self.fetch.fault(source, Fault::Corrupt, now);
                Err(reason)
            }
        }
    }

    /// Ответ источника кончился. Пришёл не весь — как обрыв: остаток попросится снова. Следующий
    /// запрос тому же источнику планировщик даёт только после этого.
    pub fn end(&mut self, source: SourceId, now: u64) {
        self.forget(source);
        self.fetch.finished(source, now);
    }

    pub fn fail(&mut self, source: SourceId, failure: Failure, now: u64) {
        let fault = match failure {
            Failure::Broken => Fault::Broken,
            Failure::Busy { retry_after_ms } => Fault::Busy { retry_after_ms },
            Failure::Refused => Fault::Refused,
        };
        self.forget(source);
        self.fetch.fault(source, fault, now);
    }

    fn forget(&mut self, source: SourceId) {
        self.answers.retain(|(id, _)| *id != source);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Узел: отвечает на `…/verified` так же, как `Kitsunebi.Verified`.
    struct Node {
        data: Vec<u8>,
        outboard: Vec<u8>,
    }

    impl Node {
        fn new(data: Vec<u8>) -> ([u8; 32], Node) {
            let mut builder = tree::TreeBuilder::new();
            let mut outboard = builder.update(&data);
            let (root, tail) = builder.finish();
            outboard.extend(tail);
            (root, Node { data, outboard })
        }

        fn answer(&self, start: u64, end: u64) -> Vec<u8> {
            let size = self.data.len() as u64;
            let (_, _, steps) = tree::plan(size, start, end);
            let mut body = size.to_le_bytes().to_vec();
            for step in steps {
                match step {
                    tree::Step::Parent(at) => {
                        body.extend_from_slice(&self.outboard[at as usize..at as usize + 64])
                    }
                    tree::Step::Leaf(from, n) => {
                        body.extend_from_slice(&self.data[from as usize..from as usize + n])
                    }
                }
            }
            body
        }
    }

    fn file(len: usize) -> Vec<u8> {
        (0..len)
            .map(|i| (i.wrapping_mul(31) ^ (i >> 9)) as u8)
            .collect()
    }

    // Драйвер: исполняет шаги, подаёт ответ кусками по 5000 байт, пишет проверенное в «файл»;
    // `spoil` портит n-й ответ.
    fn run(download: &mut Download, node: &Node, spoil: Option<usize>) -> (Vec<u8>, usize) {
        let mut out = vec![0u8; download.size() as usize];
        let (mut now, mut answers, mut rejected) = (0u64, 0usize, 0usize);
        download.add_source(1, now);

        loop {
            let steps = download.poll();
            if steps.contains(&Step::Done) {
                return (out, rejected);
            }
            for step in steps {
                if let Step::Request { source, start, end } = step {
                    let mut body = node.answer(start, end);
                    answers += 1;
                    if spoil == Some(answers) {
                        let last = body.len() - 1;
                        body[last] ^= 1;
                    }
                    let mut broken = false;
                    for part in body.chunks(5000) {
                        match download.receive(source, part, now) {
                            Ok(pieces) => {
                                for piece in pieces {
                                    let at = piece.offset as usize;
                                    out[at..at + piece.data.len()].copy_from_slice(&piece.data);
                                }
                            }
                            Err(_) => {
                                rejected += 1;
                                broken = true;
                                break;
                            }
                        }
                    }
                    if !broken {
                        download.end(source, now);
                    }
                }
            }
            now += 1_500;
            download.tick(now);
        }
    }

    #[test]
    fn a_file_downloads_verified_and_a_spoiled_answer_is_asked_again() {
        let data = file(9 * 1024 * 1024 + 321);
        let (root, node) = Node::new(data.clone());

        let mut download = Download::new(&root, data.len() as u64, None, 0).unwrap();
        let (out, rejected) = run(&mut download, &node, Some(2));
        assert_eq!(rejected, 1);
        assert_eq!(out, data);
        assert_eq!(download.verified_bytes(), data.len() as u64);
    }

    #[test]
    fn a_download_resumes_from_its_snapshot() {
        let data = file(5 * 1024 * 1024);
        let (root, node) = Node::new(data.clone());

        let mut first = Download::new(&root, data.len() as u64, None, 0).unwrap();
        first.add_source(1, 0);
        let Step::Request { source, start, end } = first.poll()[0].clone() else {
            panic!()
        };
        let answer = node.answer(start, end);
        let pieces = first
            .receive(source, &answer[..answer.len() / 2], 1)
            .unwrap();
        assert!(
            !pieces.is_empty(),
            "первые группы проверены до конца ответа"
        );
        first
            .receive(source, &answer[answer.len() / 2..], 1)
            .unwrap();
        first.end(source, 1);
        let snapshot = first.snapshot();
        assert_eq!(first.verified_bytes(), 4 * 1024 * 1024);

        let mut again = Download::new(&root, data.len() as u64, Some(&snapshot), 0).unwrap();
        again.add_source(1, 0);
        assert_eq!(
            again.poll(),
            vec![Step::Request {
                source: 1,
                start: 4 * 1024 * 1024,
                end: data.len() as u64
            }]
        );
    }

    #[test]
    fn a_wrong_address_is_refused_and_failures_wait() {
        assert!(Download::new(&[0; 31], 10, None, 0).is_err());

        let data = file(40_000);
        let (root, _node) = Node::new(data.clone());
        let mut download = Download::new(&root, data.len() as u64, None, 0).unwrap();
        download.add_source(1, 0);
        download.poll();
        download.fail(
            1,
            Failure::Busy {
                retry_after_ms: 5_000,
            },
            0,
        );
        download.tick(4_000);
        assert!(download.poll().is_empty());
        download.tick(5_000);
        assert_eq!(
            download.poll(),
            vec![Step::Request {
                source: 1,
                start: 0,
                end: 40_000
            }]
        );
    }

    #[test]
    fn a_slow_living_answer_is_not_cut_and_a_short_one_is_asked_again() {
        let data = file(3 * 1024 * 1024);
        let (root, node) = Node::new(data.clone());
        let mut download = Download::new(&root, data.len() as u64, None, 0).unwrap();
        download.add_source(1, 0);
        let Step::Request { source, start, end } = download.poll()[0].clone() else {
            panic!()
        };
        let answer = node.answer(start, end);

        // 64 КиБ раз в 5 с: запрос идёт минуту, но сторож (10 с) видит ход и не рвёт его.
        let mut now = 0;
        let cut = answer.len() * 2 / 3;
        for part in answer[..cut].chunks(64 * 1024) {
            now += 5_000;
            download.receive(source, part, now).unwrap();
            download.tick(now);
            assert!(
                download.poll().is_empty(),
                "запрос не перезапрошен на {now} мс"
            );
        }

        // Связь кончилась на трети ответа: остаток попросится снова, с первой непроверенной группы.
        let verified = download.verified_bytes();
        download.end(source, now);
        download.tick(now + 1_000);
        assert_eq!(
            download.poll(),
            vec![Step::Request {
                source: 1,
                start: verified,
                end: data.len() as u64
            }]
        );
    }
}
