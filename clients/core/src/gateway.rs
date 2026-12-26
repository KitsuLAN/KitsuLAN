// SPDX-License-Identifier: AGPL-3.0-or-later
//! Шлюз сессии как машина состояний без ввода-вывода (`docs/contracts/transport.md`, § 2).
//!
//! Драйвер подаёт на вход события сокета, таймеров и интерфейса вместе с текущим временем и
//! выполняет выходы: открыть или закрыть сокет, отправить кадр, завести таймер, догнать канал,
//! показать событие интерфейсу. Логика одна для браузера и для Tauri, проверяется без сети.
//!
//! Договор с драйвером:
//! - сокет, который закрыл сам шлюз (`Output::Close`), драйвер отвязывает, и `Input::Closed` от него
//!   уже не приходит; `Closed` — только про закрытие сервером или сетью;
//! - таймер одного вида один: новый `SetTimer` заменяет заведённый;
//! - сокетов не больше двух: основной и запасной (Р141). Запасной открывается по `OpenSpare`, его
//!   события приходят как `SpareOpened`, `SpareFrame` и `SpareClosed`, закрывается он по
//!   `CloseSpare` — с тем же правилом отвязки. По `PromoteSpare` запасной становится основным
//!   (старый основной шлюз закрыл раньше), и дальше его события — `Opened`, `Frame`, `Closed`.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

use prost::Message as _;
use prost::encoding::{WireType, encode_key, encode_varint};

use crate::channels::{Channels, Fetch, Verdict};
use crate::model::Model;
use crate::proto::common::{ClientInfo, ErrorCode, RateLimitScope};
use crate::proto::gateway::{
    self as gw, ClientFrame, Heartbeat, Resume, ServerFrame, Sync, client_frame, event,
    server_frame,
};
use crate::proto::message::{AckReadRequest, GetChannelChangesResponse};
use crate::rng::Rng;
use crate::store::MemoryStore;
use crate::traffic::Traffic;

/// Версия протокола шлюза, которую понимает клиент.
pub const PROTOCOL_VERSION: u32 = 1;
/// Сколько ждать открытия сокета: повисшее соединение не ждёт браузер или ОС (Ш-4).
const OPEN_TIMEOUT_MS: u64 = 15_000;
/// Сколько ждать `Hello` после открытия сокета.
const HELLO_TIMEOUT_MS: u64 = 15_000;
/// Сколько сессия должна прожить, чтобы пауза переподключения сбросилась: сервер, который
/// принимает и тут же роняет соединение, не получит переподключений каждые полсекунды (Ш-1).
const STABLE_SESSION_MS: u64 = 60_000;
/// «Печатает…» по каналу — не чаще половины срока, с которым сервер его гасит (§ 2.6, Ш-5);
/// срок узнаётся из пришедших `TypingStarted`, до них — по умолчанию сервера (8 с).
const TYPING_INTERVAL_MS: u64 = 4_000;
/// Подтверждение прочтения по каналу — не чаще раза в этот срок; промежуточные сливаются (Ш-9).
const ACK_INTERVAL_MS: u64 = 3_000;
/// Сколько ждать ответа на пульс после смены сети или выхода на экран.
const WAKE_TIMEOUT_MS: u64 = 2_000;
const BACKOFF_BASE_MS: u64 = 500;
/// Предел паузы переподключения на настольном клиенте.
const BACKOFF_MAX_MS: u64 = 16_000;
/// Сколько каналов фокуса смотрит сервер (`Focus.channel_ids`, Р367).
const MAX_FOCUS: usize = 4;
/// Код, которым клиент сам закрывает соединение, чтобы тут же переподключиться.
const CLOSE_RECONNECT: u16 = 4000;
const CLOSE_NORMAL: u16 = 1000;

/// Таймеры шлюза. Одного вида — не больше одного.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Timer {
    Open,
    Hello,
    /// Пауза перед новым `Sync` после `InvalidSession` (Ш-3).
    Sync,
    Heartbeat,
    Wake,
    Reconnect,
    /// Срок запасного соединения: открыться, `Hello`, `Resumed` (Р141).
    Spare,
    ChangesRetry(u64),
    /// Дослать слитое подтверждение прочтения канала.
    AckFlush(u64),
    /// Повторить мутацию, упёршуюся в предел частоты человека (Р150).
    MutationRetry(u64),
}

/// Состояние соединения для интерфейса.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum State {
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
}

#[derive(Debug)]
pub enum Input {
    /// Начать сессию.
    Start,
    /// Выйти: закрыть соединение и забыть сессию.
    Stop,
    Opened,
    Frame(Vec<u8>),
    Closed {
        code: u16,
    },
    /// События запасного сокета (Р141).
    SpareOpened,
    SpareFrame(Vec<u8>),
    SpareClosed,
    Timer(Timer),
    /// Сменилась сеть (`network`) или приложение вышло на экран: проверить, живо ли соединение, и
    /// сразу открыть запасное (Р141). В пассивном режиме запасное — только при смене сети (Р367).
    Wake {
        network: bool,
    },
    /// Режим и фокус (Р367): пассивный ли режим, открытое сообщество и каналы (до 4). До `Start` —
    /// режим первой сессии.
    Focus(gw::Focus),
    /// Кадр клиента от интерфейса: «печатает…», присутствие, участники.
    Send(Vec<u8>),
    /// Интерфейс загрузил историю канала; `pts` — из ответа `GetHistory`.
    HistoryLoaded {
        guild_id: u64,
        channel_id: u64,
        pts: u64,
    },
    /// Ответ `GetChannelChanges` — байты `GetChannelChangesResponse`.
    ChangesLoaded {
        channel_id: u64,
        body: Vec<u8>,
    },
    /// Догонка не удалась; `permanent` — повтор не поможет (401, 403, 404).
    ChangesFailed {
        channel_id: u64,
        permanent: bool,
    },
    /// Прочитано до сообщения `message_id`: уходит мутацией `AckRead` (Ш-9, Ш5.3г).
    AckRead {
        channel_id: u64,
        message_id: u64,
    },
    /// Мутация интерфейса (Ш5.3г): `field` — номер вида в `gateway.v1.Mutation.kind`, `payload` —
    /// байты запроса команды. Ядро вид не разбирает — кладёт в конверт как есть.
    Mutate {
        id: u64,
        field: u32,
        payload: Vec<u8>,
    },
}

#[derive(Debug, PartialEq, Eq)]
pub enum Output {
    Open,
    Send(Vec<u8>),
    Close {
        code: u16,
    },
    /// Запасной сокет (Р141): открыть, отправить кадр, закрыть, сделать основным.
    OpenSpare,
    SendSpare(Vec<u8>),
    CloseSpare {
        code: u16,
    },
    PromoteSpare,
    SetTimer {
        timer: Timer,
        after_ms: u64,
    },
    CancelTimer(Timer),
    /// Догнать канал: `GetChannelChanges` и ответ — в `Input::ChangesLoaded`.
    FetchChanges(Fetch),
    Emit(Event),
}

/// Что показать интерфейсу.
#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    State(State),
    /// Исходные байты `ServerFrame`: `Hello`, `Synced`, `Resumed` и события — уже по порядку `seq`
    /// и `pts`.
    Frame(Vec<u8>),
    /// Ответ догонки канала — байты `GetChannelChangesResponse`.
    Changes {
        guild_id: u64,
        channel_id: u64,
        body: Vec<u8>,
    },
    /// Продолжать бессмысленно: токен не принят (4003), сессия отозвана (4009), версия протокола
    /// не подходит (4008).
    Fatal {
        code: u16,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Socket {
    Closed,
    Opening,
    /// Открыт, ждём `Hello`.
    Hello,
    /// Ждём паузу перед новым `Sync`.
    Waiting,
    /// Отправлен `Sync` или `Resume`.
    Handshake,
    /// Пришёл `Synced` или `Resumed`.
    Live,
}

/// Запасное соединение (Р141): после смены сети открывается рядом с проверкой основного. Пока
/// `Resume` по нему не ушёл, ответ основного его отменяет; ушёл — сессия переезжает к нему.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Spare {
    None,
    Opening,
    /// Открыт, ждём `Hello`.
    Hello,
    /// Отправлен `Resume`, ждём `Resumed`.
    Resuming,
}

/// Подтверждение прочтения канала: что отправлено и что ждёт интервала.
struct Ack {
    /// Ждёт отправки; 0 — ничего.
    pending: u64,
    sent: u64,
    sent_at: Option<u64>,
}

pub struct Config {
    pub token: String,
    pub client: ClientInfo,
    /// `gw::PresenceStatus`, с которым появиться.
    pub status: i32,
    /// Зерно разброса пауз.
    pub seed: u64,
}

pub struct Gateway {
    token: String,
    client: ClientInfo,
    status: i32,
    running: bool,
    socket: Socket,
    spare: Spare,
    /// Интервал пульса из `Hello` запасного — станет основным после переезда.
    spare_heartbeat_ms: u64,
    state: State,
    session_id: Option<Vec<u8>>,
    last_seq: u64,
    heartbeat_ms: u64,
    last_frame_at: u64,
    waking: bool,
    attempts: u32,
    /// Пауза, которую назвал сервер (`Reconnect`, `RateLimited`), — вместо своей.
    server_delay: Option<u64>,
    /// С какого момента живёт текущая сессия (`Synced` или `Resumed`).
    live_since: Option<u64>,
    /// Последняя слежка за присутствием по гильдиям — досылается после переподключения (Ш-6).
    watches: BTreeMap<u64, Vec<u8>>,
    /// Последняя подписка на список участников по гильдиям — тоже досылается (Р76).
    member_lists: BTreeMap<u64, Vec<u8>>,
    /// Последняя подписка на ветки по гильдиям — тоже досылается (Р360).
    thread_subs: BTreeMap<u64, Vec<u8>>,
    /// Статус сменился вне живой сессии — дослать после `Resumed`.
    presence_dirty: bool,
    /// Когда по каналу последний раз ушло «печатает…».
    typing_sent: HashMap<u64, u64>,
    typing_interval_ms: u64,
    acks: HashMap<u64, Ack>,
    now: u64,
    rng: Rng,
    channels: Channels,
    /// Потоки аккаунта и структуры сообществ с версиями (Ш5.3в); в браузере — в памяти (Р107).
    model: Model<MemoryStore>,
    /// Мутации без ответа сервера, по порядку отправки: id и готовый кадр (Ш5.3г).
    mutations: VecDeque<(u64, Vec<u8>)>,
    /// Трафик шлюза по видам кадров (Р367).
    traffic: Traffic,
    /// Режим и фокус интерфейса (Р367) и что о них знает сессия сервера; None — сессии нет.
    focus: gw::Focus,
    focus_sent: Option<gw::Focus>,
    out: Vec<Output>,
}

impl Gateway {
    pub fn new(config: Config) -> Self {
        Self {
            token: config.token,
            client: config.client,
            status: config.status,
            running: false,
            socket: Socket::Closed,
            spare: Spare::None,
            spare_heartbeat_ms: 0,
            state: State::Disconnected,
            session_id: None,
            last_seq: 0,
            heartbeat_ms: 0,
            last_frame_at: 0,
            waking: false,
            attempts: 0,
            server_delay: None,
            live_since: None,
            watches: BTreeMap::new(),
            member_lists: BTreeMap::new(),
            thread_subs: BTreeMap::new(),
            presence_dirty: false,
            typing_sent: HashMap::new(),
            typing_interval_ms: TYPING_INTERVAL_MS,
            acks: HashMap::new(),
            now: 0,
            rng: Rng::new(config.seed),
            channels: Channels::default(),
            model: Model::new(MemoryStore::default()),
            mutations: VecDeque::new(),
            traffic: Traffic::default(),
            focus: gw::Focus::default(),
            focus_sent: None,
            out: Vec::new(),
        }
    }

    pub fn state(&self) -> State {
        self.state
    }

    /// Пришедшие и отданные на отправку кадры с запуска — по видам.
    pub fn traffic(&self) -> &Traffic {
        &self.traffic
    }

    /// Обработать вход; `now_ms` — настенные часы (§ 2.5: монотонные стоят во сне).
    pub fn handle(&mut self, now_ms: u64, input: Input) -> Vec<Output> {
        self.now = now_ms;
        if let Input::Frame(bytes) | Input::SpareFrame(bytes) = &input {
            self.traffic.received(bytes);
        }
        match input {
            Input::Start => self.start(),
            Input::Stop => self.stop(),
            Input::Opened => self.opened(),
            Input::Frame(bytes) => self.frame(now_ms, bytes),
            Input::Closed { code } => self.closed(code),
            Input::SpareOpened => self.spare_opened(),
            Input::SpareFrame(bytes) => self.spare_frame(now_ms, bytes),
            Input::SpareClosed => self.spare_closed(),
            Input::Timer(timer) => self.timer(now_ms, timer),
            Input::Wake { network } => self.wake(network),
            Input::Focus(focus) => self.set_focus(focus),
            Input::Send(bytes) => self.send_from_ui(bytes),
            Input::HistoryLoaded {
                guild_id,
                channel_id,
                pts,
            } => self.channels.history_loaded(guild_id, channel_id, pts),
            Input::ChangesLoaded { channel_id, body } => self.changes_loaded(channel_id, body),
            Input::AckRead {
                channel_id,
                message_id,
            } => self.ack(channel_id, message_id),
            Input::Mutate { id, field, payload } => {
                let frame = mutation_frame(id, self.issued_at(), field, &payload);
                self.enqueue(id, frame);
            }
            Input::ChangesFailed {
                channel_id,
                permanent,
            } => {
                if let Some(delay) = self.channels.failed(channel_id, permanent) {
                    self.set_timer(Timer::ChangesRetry(channel_id), delay);
                }
                for frame in self.channels.take_after(channel_id) {
                    self.out.push(Output::Emit(Event::Frame(frame)));
                }
            }
        }
        let out = std::mem::take(&mut self.out);
        for output in &out {
            if let Output::Send(bytes) | Output::SendSpare(bytes) = output {
                self.traffic.sent(bytes);
            }
        }
        out
    }

    // --- Жизненный цикл сокета ---

    fn start(&mut self) {
        if self.running {
            return;
        }
        self.running = true;
        self.attempts = 0;
        self.open();
    }

    fn stop(&mut self) {
        self.flush_acks();
        self.running = false;
        if self.socket != Socket::Closed {
            self.out.push(Output::Close { code: CLOSE_NORMAL });
        }
        self.socket = Socket::Closed;
        self.close_spare();
        self.session_id = None;
        self.last_seq = 0;
        self.live_since = None;
        self.focus_sent = None;
        self.watches.clear();
        self.member_lists.clear();
        self.thread_subs.clear();
        self.presence_dirty = false;
        self.typing_sent.clear();
        // Выход: модель и неподтверждённые мутации — чужие для следующего входа.
        self.model = Model::new(MemoryStore::default());
        self.mutations.clear();
        for timer in [
            Timer::Open,
            Timer::Hello,
            Timer::Sync,
            Timer::Heartbeat,
            Timer::Wake,
            Timer::Reconnect,
        ] {
            self.out.push(Output::CancelTimer(timer));
        }
        self.set_state(State::Disconnected);
    }

    fn open(&mut self) {
        self.socket = Socket::Opening;
        self.waking = false;
        if self.state == State::Disconnected {
            self.set_state(State::Connecting);
        }
        self.out.push(Output::Open);
        self.set_timer(Timer::Open, OPEN_TIMEOUT_MS);
    }

    fn opened(&mut self) {
        if self.socket != Socket::Opening {
            return;
        }
        self.socket = Socket::Hello;
        self.out.push(Output::CancelTimer(Timer::Open));
        self.set_timer(Timer::Hello, HELLO_TIMEOUT_MS);
    }

    fn closed(&mut self, code: u16) {
        if self.socket == Socket::Closed {
            return;
        }
        self.socket = Socket::Closed;
        self.cancel_connection_timers();
        if !self.running {
            self.set_state(State::Disconnected);
            return;
        }
        match code {
            4003 | 4008 | 4009 => self.fatal(code),
            // Resume с номером, которого у сессии не было: начать сессию заново.
            4005 => {
                self.forget_session();
                self.reconnect();
            }
            _ => self.reconnect_unless_spare(),
        }
    }

    /// Закрыть соединение самим и переподключиться: нет `Hello`, нет признаков жизни.
    fn drop_connection(&mut self) {
        self.out.push(Output::Close {
            code: CLOSE_RECONNECT,
        });
        self.socket = Socket::Closed;
        self.cancel_connection_timers();
        self.reconnect_unless_spare();
    }

    /// Основное закрылось. Запасное уже в пути — оно и есть переподключение, без паузы (Р141).
    fn reconnect_unless_spare(&mut self) {
        if self.spare == Spare::None {
            self.reconnect();
        } else {
            self.set_state(State::Reconnecting);
        }
    }

    fn reconnect(&mut self) {
        self.set_state(State::Reconnecting);
        if let Some(since) = self.live_since.take()
            && self.now.saturating_sub(since) >= STABLE_SESSION_MS
        {
            self.attempts = 0;
        }
        let delay = match self.server_delay.take() {
            // Сервер разносит переподключения — клиент добавляет к паузе случайную долю.
            Some(delay) => delay + self.rng.up_to(delay / 2),
            None => {
                let ceiling = (BACKOFF_BASE_MS << self.attempts.min(10)).min(BACKOFF_MAX_MS);
                ceiling / 2 + self.rng.up_to(ceiling / 2)
            }
        };
        self.attempts = self.attempts.saturating_add(1);
        self.set_timer(Timer::Reconnect, delay);
    }

    fn fatal(&mut self, code: u16) {
        self.running = false;
        if self.socket != Socket::Closed {
            self.out.push(Output::Close { code: CLOSE_NORMAL });
            self.socket = Socket::Closed;
        }
        self.cancel_connection_timers();
        self.out.push(Output::CancelTimer(Timer::Reconnect));
        self.forget_session();
        self.set_state(State::Disconnected);
        self.out.push(Output::Emit(Event::Fatal { code }));
    }

    /// Сессии больше нет — запасному продолжать нечего.
    fn forget_session(&mut self) {
        self.close_spare();
        self.session_id = None;
        self.last_seq = 0;
    }

    fn cancel_connection_timers(&mut self) {
        self.waking = false;
        for timer in [
            Timer::Open,
            Timer::Hello,
            Timer::Sync,
            Timer::Heartbeat,
            Timer::Wake,
        ] {
            self.out.push(Output::CancelTimer(timer));
        }
    }

    // --- Таймеры и живость (§ 2.5) ---

    fn timer(&mut self, now_ms: u64, timer: Timer) {
        match timer {
            Timer::Open if self.socket == Socket::Opening => self.drop_connection(),
            Timer::Hello if self.socket == Socket::Hello => self.drop_connection(),
            Timer::Sync if self.socket == Socket::Waiting => self.sync(),
            Timer::Heartbeat
                if matches!(
                    self.socket,
                    Socket::Waiting | Socket::Handshake | Socket::Live
                ) =>
            {
                // Любой кадр сервера — признак жизни; нет ни одного за два интервала — соединение мертво.
                if now_ms.saturating_sub(self.last_frame_at) > 2 * self.heartbeat_ms {
                    self.drop_connection();
                } else {
                    self.send_heartbeat();
                    self.set_timer(Timer::Heartbeat, self.heartbeat_ms);
                }
            }
            Timer::Wake if self.waking => self.drop_connection(),
            Timer::Reconnect if self.running && self.socket == Socket::Closed => self.open(),
            Timer::Spare if self.spare != Spare::None => {
                let resumed = self.spare == Spare::Resuming;
                self.close_spare();
                self.spare_failed(resumed);
            }
            Timer::AckFlush(channel_id) => self.send_ack(channel_id),
            // Живая сессия — снова; иначе мутация уйдёт после `Synced` или `Resumed`.
            Timer::MutationRetry(id) if self.socket == Socket::Live => {
                if let Some((_, frame)) = self.mutations.iter().find(|(queued, _)| *queued == id) {
                    self.out.push(Output::Send(frame.clone()));
                }
            }
            Timer::ChangesRetry(channel_id) => {
                if let Some(fetch) = self.channels.retry(channel_id) {
                    self.out.push(Output::FetchChanges(fetch));
                }
            }
            _ => {}
        }
    }

    fn wake(&mut self, network: bool) {
        match self.socket {
            Socket::Waiting | Socket::Handshake | Socket::Live => {
                self.send_heartbeat();
                self.waking = true;
                self.set_timer(Timer::Wake, WAKE_TIMEOUT_MS);
                // Живую сессию запасное продолжит по `Resume`, не дожидаясь срока пульса (Р141). В
                // пассивном режиме возврат на экран его не открывает: хватит пульса (Р367).
                if self.socket == Socket::Live
                    && self.spare == Spare::None
                    && (network || !self.focus.passive)
                {
                    self.spare = Spare::Opening;
                    self.out.push(Output::OpenSpare);
                    self.set_timer(Timer::Spare, OPEN_TIMEOUT_MS);
                }
            }
            // Ждём паузу переподключения — сеть вернулась, ждать незачем.
            Socket::Closed if self.running && self.spare == Spare::None => {
                self.out.push(Output::CancelTimer(Timer::Reconnect));
                self.open();
            }
            _ => {}
        }
    }

    fn send_heartbeat(&mut self) {
        self.send(client_frame::Kind::Heartbeat(Heartbeat {
            last_seq: self.last_seq,
        }));
    }

    // --- Запасное соединение (Р141) ---

    fn close_spare(&mut self) {
        if self.spare == Spare::None {
            return;
        }
        self.spare = Spare::None;
        self.out.push(Output::CloseSpare { code: CLOSE_NORMAL });
        self.out.push(Output::CancelTimer(Timer::Spare));
    }

    fn spare_opened(&mut self) {
        if self.spare != Spare::Opening {
            return;
        }
        self.spare = Spare::Hello;
        self.set_timer(Timer::Spare, HELLO_TIMEOUT_MS);
    }

    fn spare_frame(&mut self, now_ms: u64, bytes: Vec<u8>) {
        if !matches!(self.spare, Spare::Hello | Spare::Resuming) {
            return;
        }
        let kind = ServerFrame::decode(bytes.as_slice())
            .ok()
            .and_then(|frame| frame.kind);
        match (self.spare, kind) {
            (Spare::Hello, Some(server_frame::Kind::Hello(hello))) => self.spare_hello(&hello),
            (Spare::Resuming, Some(server_frame::Kind::Resumed(_))) => self.promote(now_ms, bytes),
            // Сервер сессию не перенёс — она осталась у основного.
            (_, Some(server_frame::Kind::InvalidSession(_))) => {
                self.close_spare();
                self.spare_failed(false);
            }
            (spare, _) => {
                self.close_spare();
                self.spare_failed(spare == Spare::Resuming);
            }
        }
    }

    /// `Hello` по запасному, а основное так и молчит: продолжить сессию здесь.
    fn spare_hello(&mut self, hello: &gw::Hello) {
        let supported =
            (hello.min_protocol_version..=hello.max_protocol_version).contains(&PROTOCOL_VERSION);
        let Some(session_id) = self.session_id.clone().filter(|_| supported) else {
            self.close_spare();
            self.spare_failed(false);
            return;
        };
        self.spare = Spare::Resuming;
        self.spare_heartbeat_ms = u64::from(hello.heartbeat_interval_ms.max(1_000));
        let resume = ClientFrame {
            kind: Some(client_frame::Kind::Resume(Resume {
                token: self.token.clone(),
                session_id,
                last_seq: self.last_seq,
            })),
        };
        self.out.push(Output::SendSpare(resume.encode_to_vec()));
        self.set_timer(Timer::Spare, HELLO_TIMEOUT_MS);
    }

    /// `Resumed` по запасному: сессия уже у него. Старое закрыть, запасное сделать основным и
    /// дальше — как после `Resume` по основному: досылки, мутации, повторы отсекаются по `seq`.
    fn promote(&mut self, now_ms: u64, bytes: Vec<u8>) {
        if self.socket != Socket::Closed {
            self.out.push(Output::Close { code: CLOSE_NORMAL });
        }
        self.cancel_connection_timers();
        self.out.push(Output::CancelTimer(Timer::Spare));
        self.out.push(Output::PromoteSpare);
        self.spare = Spare::None;
        self.socket = Socket::Handshake;
        self.heartbeat_ms = self.spare_heartbeat_ms;
        self.set_timer(Timer::Heartbeat, self.heartbeat_ms);
        self.frame(now_ms, bytes);
    }

    fn spare_closed(&mut self) {
        if self.spare == Spare::None {
            return;
        }
        let resumed = self.spare == Spare::Resuming;
        self.spare = Spare::None;
        self.out.push(Output::CancelTimer(Timer::Spare));
        self.spare_failed(resumed);
    }

    /// Запасное не вышло (уже закрыто). Основное закрыто — обычное переподключение. `Resume` по
    /// запасному ушёл — где сессия, неизвестно: основное тоже переподключить. Иначе основное
    /// решит само, по пульсу.
    fn spare_failed(&mut self, resumed: bool) {
        if !self.running {
            return;
        }
        if self.socket == Socket::Closed {
            self.reconnect();
        } else if resumed {
            self.drop_connection();
        }
    }

    // --- Кадры сервера ---

    fn frame(&mut self, now_ms: u64, bytes: Vec<u8>) {
        if matches!(self.socket, Socket::Closed | Socket::Opening) {
            return;
        }
        self.last_frame_at = now_ms;
        if self.waking {
            self.waking = false;
            self.out.push(Output::CancelTimer(Timer::Wake));
            // Основное живо. Запасное, которое ещё не отправило `Resume`, не нужно; отправило —
            // сессия уже переезжает, его ждём.
            if self.spare != Spare::Resuming {
                self.close_spare();
            }
        }
        let Ok(frame) = ServerFrame::decode(bytes.as_slice()) else {
            // Кадр не разобрался: сбой связи или чужой сервер — переподключиться.
            self.drop_connection();
            return;
        };
        if frame.seq != 0 {
            // Повтор после Resume — уже получено.
            if frame.seq <= self.last_seq {
                return;
            }
            self.last_seq = frame.seq;
        }
        // Неизвестный вид кадра (новая схема): номер уже учтён, остальное пропускаем (§ 3).
        let Some(kind) = frame.kind else { return };
        match kind {
            server_frame::Kind::Hello(hello) => self.hello(hello, bytes),
            server_frame::Kind::HeartbeatAck(_) => {}
            server_frame::Kind::Synced(synced) => {
                self.session_id = Some(synced.session_id.clone());
                // Статус уже ушёл в Sync.
                self.presence_dirty = false;
                self.live();
                // Головы всех видимых каналов — сообществ и личных: остальные пропали.
                let visible: HashSet<u64> = synced
                    .channel_states
                    .iter()
                    .map(|state| state.channel_id)
                    .collect();
                self.channels.retain(&visible);
                let states = synced.channel_states.clone();
                // Сервер прислал разницу от версий модели — интерфейсу нужен полный снимок.
                let full = ServerFrame {
                    seq: 0,
                    kind: Some(server_frame::Kind::Synced(
                        self.model.apply_synced(synced, &visible),
                    )),
                };
                self.out
                    .push(Output::Emit(Event::Frame(full.encode_to_vec())));
                for state in &states {
                    self.track(state);
                }
                self.send_focus();
                self.resend_subscriptions();
                self.resend_mutations();
            }
            server_frame::Kind::Resumed(_) => {
                self.live();
                self.out.push(Output::Emit(Event::Frame(bytes)));
                if std::mem::take(&mut self.presence_dirty) {
                    self.send(client_frame::Kind::UpdatePresence(gw::UpdatePresence {
                        status: self.status,
                    }));
                }
                self.send_focus();
                self.resend_subscriptions();
                self.resend_mutations();
            }
            server_frame::Kind::InvalidSession(invalid) => {
                if invalid.resumable {
                    self.drop_connection();
                } else {
                    // Сокет открыт и ждёт: новая сессия в нём же — после случайной паузы, которую
                    // разрешил сервер (Ш-3). Кеш каналов не выбрасывается: загруженные каналы
                    // догонятся по `pts` из нового `Synced`.
                    self.forget_session();
                    let spread = u64::from(invalid.identify_spread_ms);
                    if spread == 0 {
                        self.sync();
                    } else {
                        self.socket = Socket::Waiting;
                        let pause = self.rng.up_to(spread);
                        self.set_timer(Timer::Sync, pause);
                    }
                }
            }
            // Плановая остановка копии сервера (Р343): переподключиться через названную паузу.
            // Интерфейсу — сам кадр: обрыв плановый, «нет связи» показывать рано (Р354).
            server_frame::Kind::Reconnect(reconnect) => {
                self.server_delay = Some(u64::from(reconnect.delay_ms));
                self.out.push(Output::Emit(Event::Frame(bytes)));
                self.drop_connection();
            }
            // Ответ на мутацию (Ш5.3г): снять с очереди, ответ — интерфейсу. Предел частоты
            // человека (Р150) — не отказ: мутация ждёт в очереди и уходит снова (сервер её не
            // запомнил), интерфейс ничего не видит.
            server_frame::Kind::MutationResult(result) => {
                if let Some(retry_after_ms) = command_limited(&result) {
                    self.set_timer(Timer::MutationRetry(result.mutation_id), retry_after_ms);
                    return;
                }
                self.mutations.retain(|(id, _)| *id != result.mutation_id);
                self.out.push(Output::Emit(Event::Frame(bytes)));
            }
            server_frame::Kind::RateLimited(limited) => {
                // Следом сервер закроет соединение кодом 4006.
                self.server_delay = Some(u64::from(limited.retry_after_ms));
            }
            server_frame::Kind::Event(event) => self.event(event, bytes),
        }
    }

    fn hello(&mut self, hello: gw::Hello, bytes: Vec<u8>) {
        if self.socket != Socket::Hello {
            return;
        }
        self.out.push(Output::CancelTimer(Timer::Hello));
        if !(hello.min_protocol_version..=hello.max_protocol_version).contains(&PROTOCOL_VERSION) {
            self.fatal(4008);
            return;
        }
        self.heartbeat_ms = u64::from(hello.heartbeat_interval_ms.max(1_000));
        // Первый пульс — в случайный момент интервала, дальше ровно: клиенты, пришедшие разом
        // после перезапуска сервера, не пульсируют в такт (Ш-2).
        let first = 1 + self.rng.up_to(self.heartbeat_ms - 1);
        self.set_timer(Timer::Heartbeat, first);
        self.out.push(Output::Emit(Event::Frame(bytes)));
        match self.session_id.clone() {
            Some(session_id) => {
                self.socket = Socket::Handshake;
                self.send(client_frame::Kind::Resume(Resume {
                    token: self.token.clone(),
                    session_id,
                    last_seq: self.last_seq,
                }));
            }
            None => self.sync(),
        }
    }

    /// Новая сессия (Ш5.3б). Локальной базы ещё нет (Ш5.3в) — версии потоков нулевые, и
    /// `Synced` несёт всё. Режим — с начала сессии, фокус у неё пуст (Р367).
    fn sync(&mut self) {
        self.socket = Socket::Handshake;
        self.focus_sent = Some(gw::Focus {
            passive: self.focus.passive,
            ..Default::default()
        });
        // Что модель уже знает — сервер пришлёт только разницу (Ш5.3в).
        let known = self.model.known();
        self.send(client_frame::Kind::Sync(Sync {
            token: self.token.clone(),
            client: Some(self.client.clone()),
            protocol_version: PROTOCOL_VERSION,
            status: self.status,
            account_version: known.account_version,
            guilds: known.guilds,
            instance_version: known.instance_version,
            passive: self.focus.passive,
        }));
    }

    /// `Synced` или `Resumed`: соединение живо. Пауза переподключения сбросится, если сессия
    /// проживёт `STABLE_SESSION_MS` (§ 2.5, Ш-1).
    fn live(&mut self) {
        self.socket = Socket::Live;
        self.live_since = Some(self.now);
        self.set_state(State::Connected);
    }

    /// Слежку за присутствием, подписки на списки участников и на ветки сервер не помнит между
    /// сессиями — дослать последние (Ш-6, Р76, Р360).
    fn resend_subscriptions(&mut self) {
        let frames: Vec<Vec<u8>> = self
            .watches
            .values()
            .chain(self.member_lists.values())
            .chain(self.thread_subs.values())
            .cloned()
            .collect();
        self.out.extend(frames.into_iter().map(Output::Send));
    }

    fn event(&mut self, event: gw::Event, bytes: Vec<u8>) {
        use event::Kind;
        // Потоки аккаунта и структуры сообществ — в модель, до интерфейса.
        self.model.apply_event(&event, self.now);
        if let Some(Kind::TypingStarted(typing)) = &event.kind {
            self.typing_interval_ms = (u64::from(typing.ttl_ms) / 2).max(1_000);
        }
        let pts = match &event.kind {
            Some(Kind::MessageCreated(created)) => created
                .message
                .as_ref()
                .map(|m| (m.guild_id, m.channel_id, created.pts)),
            Some(Kind::MessageUpdated(updated)) => updated
                .message
                .as_ref()
                .map(|m| (m.guild_id, m.channel_id, updated.pts)),
            Some(Kind::MessagesDeleted(deleted)) => {
                Some((deleted.guild_id, deleted.channel_id, deleted.pts))
            }
            // Реакции и закрепы — тоже изменения канала (Ш4в, Р75).
            Some(Kind::ReactionUpdated(reaction)) => {
                Some((reaction.guild_id, reaction.channel_id, reaction.pts))
            }
            // Сняты все реакции или все одним эмодзи (Р294).
            Some(Kind::ReactionsCleared(cleared)) => {
                Some((cleared.guild_id, cleared.channel_id, cleared.pts))
            }
            Some(Kind::PinUpdated(pin)) => Some((pin.guild_id, pin.channel_id, pin.pts)),
            _ => None,
        };
        if let Some((guild_id, channel_id, pts)) = pts {
            match self.channels.accept(guild_id, channel_id, pts, &bytes) {
                Verdict::Apply => self.out.push(Output::Emit(Event::Frame(bytes))),
                Verdict::Duplicate => {}
                Verdict::Hold { fetch } => self.out.extend(fetch.map(Output::FetchChanges)),
            }
            return;
        }
        match &event.kind {
            Some(Kind::GuildCreated(created)) => {
                for state in created.snapshot.iter().flat_map(|s| &s.channel_states) {
                    self.track(state);
                }
            }
            // Головы веток (Р360): созданная, добавили в неё, список подписки.
            Some(Kind::ThreadCreated(created)) => {
                if let Some(state) = &created.state {
                    self.track(state);
                }
            }
            Some(Kind::ThreadListSync(sync)) => {
                for state in &sync.states {
                    self.track(state);
                }
            }
            Some(Kind::ThreadDeleted(deleted)) => self.channels.remove(deleted.thread_id),
            Some(Kind::GuildDeleted(deleted)) if !deleted.unavailable => {
                self.channels.remove_guild(deleted.guild_id);
                self.watches.remove(&deleted.guild_id);
                self.member_lists.remove(&deleted.guild_id);
                self.thread_subs.remove(&deleted.guild_id);
            }
            Some(Kind::ChannelCreated(created)) => {
                if let Some(state) = &created.state {
                    self.track(state);
                }
            }
            Some(Kind::ChannelDeleted(deleted)) => self.channels.remove(deleted.channel_id),
            Some(Kind::DirectGroupChanged(change)) if change.group.is_empty() => {
                self.channels.remove(change.channel_id);
            }
            Some(Kind::DirectChannelClosed(closed)) => self.channels.remove(closed.channel_id),
            Some(Kind::DirectChannelCreated(created)) => {
                if let Some(state) = &created.state {
                    self.track(state);
                }
            }
            // Головы каналов вне фокуса (Р367); интерфейсу — для непрочитанного.
            Some(Kind::ChannelHeads(heads)) => {
                for state in &heads.heads {
                    self.track(state);
                }
            }
            // Прочитанное канала, который догоняется, — после догонки: в нём уже учтено придержанное.
            Some(Kind::ReadStateUpdated(updated)) => {
                if let Some(read) = &updated.read_state
                    && self.channels.hold_after(read.channel_id, &bytes)
                {
                    return;
                }
            }
            _ => {}
        }
        self.out.push(Output::Emit(Event::Frame(bytes)));
    }

    /// Голова канала. Загруженный канал, ушедший вперёд, догоняется; в пассивном режиме вне фокуса —
    /// когда его откроют (Р367).
    fn track(&mut self, state: &crate::proto::message::ChannelState) {
        let defer = self.focus.passive && !self.focus.channel_ids.contains(&state.channel_id);
        if let Some(fetch) = self.channels.on_state(state, defer) {
            self.out.push(Output::FetchChanges(fetch));
        }
    }

    // --- Режим и фокус (Р367) ---

    /// Интерфейс сменил режим или фокус. Отставшие каналы, вошедшие в фокус, догоняются в любом
    /// режиме: их история у интерфейса старше сервера.
    fn set_focus(&mut self, mut focus: gw::Focus) {
        focus.channel_ids.truncate(MAX_FOCUS);
        for &channel_id in &focus.channel_ids {
            if let Some(fetch) = self.channels.open(channel_id) {
                self.out.push(Output::FetchChanges(fetch));
            }
        }
        self.focus = focus;
        self.send_focus();
    }

    /// Кадр `Focus` живой сессии, если она знает другое. В обычном режиме фокус серверу не нужен:
    /// кадр уходит, только чтобы выйти из пассивного.
    fn send_focus(&mut self) {
        let Some(sent) = &self.focus_sent else {
            return;
        };
        if self.socket != Socket::Live
            || *sent == self.focus
            || !(sent.passive || self.focus.passive)
        {
            return;
        }
        self.focus_sent = Some(self.focus.clone());
        self.send(client_frame::Kind::Focus(self.focus.clone()));
    }

    fn changes_loaded(&mut self, channel_id: u64, body: Vec<u8>) {
        let Ok(response) = GetChannelChangesResponse::decode(body.as_slice()) else {
            if let Some(delay) = self.channels.failed(channel_id, false) {
                self.set_timer(Timer::ChangesRetry(channel_id), delay);
            }
            return;
        };
        let Some(guild_id) = self.channels.guild_of(channel_id) else {
            return;
        };
        let Some(caught) = self.channels.caught_up(channel_id, &response) else {
            return;
        };
        self.out.push(Output::Emit(Event::Changes {
            guild_id,
            channel_id,
            body,
        }));
        for frame in caught.release {
            self.out.push(Output::Emit(Event::Frame(frame)));
        }
        self.out.extend(caught.fetch.map(Output::FetchChanges));
    }

    // --- Прочитанное (Ш-9) ---

    fn ack(&mut self, channel_id: u64, message_id: u64) {
        let now = self.now;
        let ack = self.acks.entry(channel_id).or_insert(Ack {
            pending: 0,
            sent: 0,
            sent_at: None,
        });
        // Прочитанное только растёт: старое и уже отправленное — не кадр.
        if message_id <= ack.sent.max(ack.pending) {
            return;
        }
        let waiting = ack.pending != 0;
        ack.pending = message_id;
        match ack.sent_at {
            Some(sent_at) if now.saturating_sub(sent_at) < ACK_INTERVAL_MS => {
                if !waiting {
                    let after = ACK_INTERVAL_MS - now.saturating_sub(sent_at);
                    self.set_timer(Timer::AckFlush(channel_id), after);
                }
            }
            _ => self.send_ack(channel_id),
        }
    }

    fn send_ack(&mut self, channel_id: u64) {
        let now = self.now;
        let Some(ack) = self.acks.get_mut(&channel_id) else {
            return;
        };
        if ack.pending == 0 {
            return;
        }
        let message_id = ack.pending;
        ack.sent = ack.sent.max(ack.pending);
        ack.pending = 0;
        ack.sent_at = Some(now);
        // Отметка — мутация: очередь доставит её и после обрыва (Ш5.3г).
        let id = self.rng.next();
        let request = AckReadRequest {
            channel_id,
            message_id,
        };
        let frame = mutation_frame(
            id,
            self.issued_at(),
            MUTATION_ACK_READ,
            &request.encode_to_vec(),
        );
        self.enqueue(id, frame);
    }

    // --- Мутации (Ш5.3г) ---

    /// В очередь неподтверждённых; живая сессия — отправить сразу, иначе — после `Synced` или
    /// `Resumed`. Ответ сервера (`MutationResult`) снимает мутацию с очереди.
    fn enqueue(&mut self, id: u64, frame: Vec<u8>) {
        if self.socket == Socket::Live {
            self.out.push(Output::Send(frame.clone()));
        }
        self.mutations.push_back((id, frame));
    }

    /// Новая или продолженная сессия: неподтверждённые — снова, по порядку. Повтор сервер узнаёт
    /// по id и отвечает сохранённым.
    fn resend_mutations(&mut self) {
        for (_, frame) in &self.mutations {
            self.out.push(Output::Send(frame.clone()));
        }
    }

    /// Время действия для офлайн-правил (Р23): настенные часы, когда интерфейс его попросил.
    fn issued_at(&self) -> i64 {
        i64::try_from(self.now).unwrap_or(i64::MAX)
    }

    /// Выход: всё слитое уходит сразу, не дожидаясь интервала.
    fn flush_acks(&mut self) {
        let waiting: Vec<u64> = self
            .acks
            .iter()
            .filter(|(_, ack)| ack.pending != 0)
            .map(|(&channel_id, _)| channel_id)
            .collect();
        for channel_id in waiting {
            self.out
                .push(Output::CancelTimer(Timer::AckFlush(channel_id)));
            self.send_ack(channel_id);
        }
        self.acks.clear();
    }

    // --- Кадры клиента ---

    fn send_from_ui(&mut self, bytes: Vec<u8>) {
        let Ok(frame) = ClientFrame::decode(bytes.as_slice()) else {
            return;
        };
        let live = self.socket == Socket::Live;
        match frame.kind {
            // Статус запоминается для следующего Sync, а вне живой сессии — и для Resumed.
            Some(client_frame::Kind::UpdatePresence(update)) => {
                // Тот же статус ещё раз — не кадр (Ш-5).
                if update.status == self.status && !self.presence_dirty {
                    return;
                }
                self.status = update.status;
                self.presence_dirty = !live;
            }
            // Последняя слежка по гильдии; пустая — перестать следить.
            Some(client_frame::Kind::WatchPresence(watch)) => {
                if self.watches.get(&watch.guild_id) == Some(&bytes) {
                    return;
                }
                if watch.user_ids.is_empty() {
                    self.watches.remove(&watch.guild_id);
                } else {
                    self.watches.insert(watch.guild_id, bytes.clone());
                }
            }
            // Последняя подписка на список по гильдии; пустая — отписаться. Отписка без
            // подписки — не кадр.
            Some(client_frame::Kind::SubscribeMemberList(sub)) => {
                // Р372: повтор тех же диапазонов с row_ops запрашивает полное окно
                // после потери базы изменений или возврата в канал.
                if !sub.row_ops && self.member_lists.get(&sub.guild_id) == Some(&bytes) {
                    return;
                }
                if sub.ranges.is_empty() {
                    if self.member_lists.remove(&sub.guild_id).is_none() {
                        return;
                    }
                } else {
                    self.member_lists.insert(sub.guild_id, bytes.clone());
                }
            }
            // Последняя подписка на ветки по гильдии (Р360); пустая — отписаться. Отписка без
            // подписки — не кадр.
            Some(client_frame::Kind::SubscribeThreads(sub)) => {
                if self.thread_subs.get(&sub.guild_id) == Some(&bytes) {
                    return;
                }
                if !sub.active && sub.member_list_thread_ids.is_empty() {
                    if self.thread_subs.remove(&sub.guild_id).is_none() {
                        return;
                    }
                } else {
                    self.thread_subs.insert(sub.guild_id, bytes.clone());
                }
            }
            // Мимолётное: вне сессии «печатает…» устареет. По каналу — не чаще интервала (Ш-5).
            Some(client_frame::Kind::StartTyping(typing)) => {
                let now = self.now;
                let interval = self.typing_interval_ms;
                if self
                    .typing_sent
                    .get(&typing.channel_id)
                    .is_some_and(|&sent| now.saturating_sub(sent) < interval)
                {
                    return;
                }
                if live {
                    self.typing_sent
                        .retain(|_, sent| now.saturating_sub(*sent) < interval);
                    self.typing_sent.insert(typing.channel_id, now);
                }
            }
            // Участников интерфейс запросит снова после переподключения.
            Some(client_frame::Kind::RequestMembers(_)) => {}
            // Голос (Ш7) — только в живой сессии: вне её вход ответа не дождётся, а клиент
            // голоса повторит сам.
            Some(client_frame::Kind::UpdateVoiceState(_)) => {}
            // Вход, продолжение и пульс — дело шлюза, не интерфейса.
            _ => return,
        }
        if live {
            self.out.push(Output::Send(bytes));
        }
    }

    fn send(&mut self, kind: client_frame::Kind) {
        self.out.push(Output::Send(
            ClientFrame { kind: Some(kind) }.encode_to_vec(),
        ));
    }

    fn set_timer(&mut self, timer: Timer, after_ms: u64) {
        self.out.push(Output::SetTimer { timer, after_ms });
    }

    fn set_state(&mut self, state: State) {
        if self.state != state {
            self.state = state;
            self.out.push(Output::Emit(Event::State(state)));
        }
    }
}

// Номера полей контракта (`gateway.v1`), из которых ядро собирает кадр мутации само; сверяют тесты.
/// `ClientFrame.kind.mutation`.
const CLIENT_FRAME_MUTATION: u32 = 9;
/// `Mutation.mutation_id` и `Mutation.issued_at_ms`.
const MUTATION_ID: u32 = 2;
const MUTATION_ISSUED_AT: u32 = 3;
/// `Mutation.kind.ack_read`.
const MUTATION_ACK_READ: u32 = 17;

/// Мутация упёрлась в предел частоты человека (`RATE_LIMITED` с областью «команда», Р150) — через
/// сколько повторить. Медленный режим канала и прочие отказы — ответ интерфейсу, как есть.
fn command_limited(result: &gw::MutationResult) -> Option<u64> {
    let error = result.error.as_ref()?;
    let limited = error.code == ErrorCode::RateLimited as i32
        && error.rate_limit_scope == RateLimitScope::Command as i32;
    limited.then(|| u64::from(error.retry_after_ms).max(1))
}

/// Кадр мутации (Ш5.3г): конверт ядро собирает само, вид — тело запроса как есть, под номером
/// `field`. Типизированный `Mutation` потянул бы в WASM кодирование всех команд.
pub(crate) fn mutation_frame(id: u64, issued_at_ms: i64, field: u32, payload: &[u8]) -> Vec<u8> {
    let mut mutation = Vec::with_capacity(payload.len() + 24);
    prost::encoding::fixed64::encode(MUTATION_ID, &id, &mut mutation);
    if issued_at_ms != 0 {
        prost::encoding::int64::encode(MUTATION_ISSUED_AT, &issued_at_ms, &mut mutation);
    }
    encode_key(field, WireType::LengthDelimited, &mut mutation);
    encode_varint(payload.len() as u64, &mut mutation);
    mutation.extend_from_slice(payload);
    let mut frame = Vec::with_capacity(mutation.len() + 4);
    encode_key(CLIENT_FRAME_MUTATION, WireType::LengthDelimited, &mut frame);
    encode_varint(mutation.len() as u64, &mut frame);
    frame.extend(mutation);
    frame
}
