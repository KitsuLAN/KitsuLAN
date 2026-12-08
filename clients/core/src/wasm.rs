// SPDX-License-Identifier: AGPL-3.0-or-later
//! Драйвер браузера: WebSocket, таймеры и `fetch` вокруг [`Gateway`]. Наружу — один класс
//! `GatewayCore`; события интерфейсу — объектами через `onEvent`:
//!
//! - `{type: 'state', state: 'connecting' | 'connected' | 'reconnecting' | 'disconnected'}`;
//! - `{type: 'frame', bytes}` — `ServerFrame` в порядке `seq` и `pts`;
//! - `{type: 'changes', guildId, channelId, bytes}` — ответ догонки канала;
//! - `{type: 'fatal', code}` — продолжать бессмысленно (токен, отзыв, версия).
//!
//! Глобальные `setTimeout`, `clearTimeout` и `fetch` есть и в окне, и в воркере — ядро можно
//! унести в воркер без правок.

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::rc::{Rc, Weak};

use js_sys::{ArrayBuffer, BigInt, Function, Object, Promise, Reflect, Uint8Array};
use prost::Message as _;
use wasm_bindgen::JsCast;
use wasm_bindgen::prelude::*;
use wasm_bindgen_futures::JsFuture;
use web_sys::{
    AbortController, BinaryType, CloseEvent, Headers, MessageEvent, Request, RequestInit, Response,
    WebSocket,
};

use crate::channels::Fetch;
use crate::gateway::{Config, Event, Gateway, Input, Output, State, Timer};
use crate::proto::common::ClientInfo;
use crate::proto::gateway::Focus;
use crate::proto::message::GetChannelChangesRequest;
use crate::traffic::Direction;

/// Предел отставания догонки канала (Р105): дальше — последние сообщения вместо долгой догонки.
/// Ядро ограничивает его сверху; выбор по сети (меньше по мобильной) — у нативного клиента.
const MAX_LAG: u32 = 1_000;

#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_name = setTimeout)]
    fn set_timeout(handler: &Function, ms: i32, token: u32) -> i32;
    #[wasm_bindgen(js_name = clearTimeout)]
    fn clear_timeout(id: i32);
    #[wasm_bindgen(js_name = setTimeout)]
    fn set_timeout_once(handler: &JsValue, ms: i32) -> i32;
    #[wasm_bindgen(js_name = fetch)]
    fn fetch_request(request: &Request) -> Promise;
}

/// Срок запроса догонки: повисший запрос не держит канал в догонке вечно (Ш-7).
const FETCH_TIMEOUT_MS: i32 = 15_000;

/// Неудача запроса: `Some(status)` — ответ сервера с ошибкой, `None` — сеть или срок.
type FetchError = Option<u16>;

fn now_ms() -> u64 {
    js_sys::Date::now() as u64
}

/// Замыкания, которые живут столько же, сколько драйвер: одни на все сокеты и таймеры.
struct Callbacks {
    open: Closure<dyn FnMut(web_sys::Event)>,
    message: Closure<dyn FnMut(MessageEvent)>,
    close: Closure<dyn FnMut(CloseEvent)>,
    timer: Closure<dyn FnMut(u32)>,
}

#[derive(Default)]
struct Io {
    socket: Option<WebSocket>,
    /// Запасной сокет на время смены сети (Р141).
    spare: Option<WebSocket>,
    /// Заведённые таймеры: вид → (метка, id `setTimeout`).
    timers: HashMap<Timer, (u32, i32)>,
    labels: HashMap<u32, Timer>,
    next_label: u32,
}

struct Driver {
    gateway: RefCell<Gateway>,
    io: RefCell<Io>,
    queue: RefCell<VecDeque<Input>>,
    busy: Cell<bool>,
    callbacks: RefCell<Option<Callbacks>>,
    gateway_url: String,
    rpc_base_url: String,
    token: String,
    on_event: Function,
}

impl Driver {
    /// Входы обрабатываются строго по одному: интерфейс может позвать ядро из `onEvent`, и такой
    /// вход встанет в очередь за текущим, а не вклинится в его середину.
    fn post(self: &Rc<Self>, input: Input) {
        self.queue.borrow_mut().push_back(input);
        if self.busy.replace(true) {
            return;
        }
        loop {
            let next = self.queue.borrow_mut().pop_front();
            let Some(input) = next else { break };
            let outputs = self.gateway.borrow_mut().handle(now_ms(), input);
            for output in outputs {
                self.perform(output);
            }
        }
        self.busy.set(false);
    }

    fn perform(self: &Rc<Self>, output: Output) {
        match output {
            Output::Open => match self.connect() {
                Some(socket) => self.io.borrow_mut().socket = Some(socket),
                // Адрес не принят браузером — как обрыв: шлюз сам решит, когда пробовать снова.
                None => self.post(Input::Closed { code: 1006 }),
            },
            Output::OpenSpare => match self.connect() {
                Some(socket) => self.io.borrow_mut().spare = Some(socket),
                None => self.post(Input::SpareClosed),
            },
            Output::Send(bytes) => send(self.io.borrow().socket.as_ref(), &bytes),
            Output::SendSpare(bytes) => send(self.io.borrow().spare.as_ref(), &bytes),
            Output::Close { code } => close(self.io.borrow_mut().socket.take(), code),
            Output::CloseSpare { code } => close(self.io.borrow_mut().spare.take(), code),
            Output::PromoteSpare => {
                let mut io = self.io.borrow_mut();
                io.socket = io.spare.take();
            }
            Output::SetTimer { timer, after_ms } => self.set_timer(timer, after_ms),
            Output::CancelTimer(timer) => self.cancel_timer(timer),
            Output::FetchChanges(fetch) => self.fetch_changes(fetch),
            Output::Emit(event) => self.emit(event),
        }
    }

    /// Новый сокет с общими замыканиями; `None` — адрес не принят браузером.
    fn connect(&self) -> Option<WebSocket> {
        let socket = WebSocket::new(&self.gateway_url).ok()?;
        socket.set_binary_type(BinaryType::Arraybuffer);
        if let Some(callbacks) = &*self.callbacks.borrow() {
            socket.set_onopen(Some(callbacks.open.as_ref().unchecked_ref()));
            socket.set_onmessage(Some(callbacks.message.as_ref().unchecked_ref()));
            socket.set_onclose(Some(callbacks.close.as_ref().unchecked_ref()));
        }
        Some(socket)
    }

    /// Чей это сокет: замыкания общие, различает их цель события.
    fn line(&self, event: &web_sys::Event) -> Option<Line> {
        let target = JsValue::from(event.target()?);
        let io = self.io.borrow();
        if io
            .socket
            .as_ref()
            .is_some_and(|socket| AsRef::<JsValue>::as_ref(socket) == &target)
        {
            Some(Line::Main)
        } else if io
            .spare
            .as_ref()
            .is_some_and(|socket| AsRef::<JsValue>::as_ref(socket) == &target)
        {
            Some(Line::Spare)
        } else {
            None
        }
    }

    fn set_timer(&self, timer: Timer, after_ms: u64) {
        self.cancel_timer(timer);
        let Some(callbacks) = &*self.callbacks.borrow() else {
            return;
        };
        let mut io = self.io.borrow_mut();
        io.next_label = io.next_label.wrapping_add(1);
        let label = io.next_label;
        let delay = i32::try_from(after_ms).unwrap_or(i32::MAX);
        let id = set_timeout(callbacks.timer.as_ref().unchecked_ref(), delay, label);
        io.timers.insert(timer, (label, id));
        io.labels.insert(label, timer);
    }

    fn cancel_timer(&self, timer: Timer) {
        let mut io = self.io.borrow_mut();
        if let Some((label, id)) = io.timers.remove(&timer) {
            io.labels.remove(&label);
            clear_timeout(id);
        }
    }

    fn timer_fired(self: &Rc<Self>, label: u32) {
        let timer = {
            let mut io = self.io.borrow_mut();
            let Some(timer) = io.labels.remove(&label) else {
                return;
            };
            io.timers.remove(&timer);
            timer
        };
        self.post(Input::Timer(timer));
    }

    /// `GetChannelChanges` по Connect: POST с бинарным Protobuf и токеном в заголовке.
    fn fetch_changes(self: &Rc<Self>, fetch: Fetch) {
        let url = format!(
            "{}/rpc/kitsulan.message.v1.MessageService/GetChannelChanges",
            self.rpc_base_url
        );
        // Канал знает своего владельца сам (Р90): сообщества в запросе нет.
        let body = GetChannelChangesRequest {
            channel_id: fetch.channel_id,
            since_pts: fetch.since_pts,
            limit: 0,
            max_lag: MAX_LAG,
        }
        .encode_to_vec();
        let token = self.token.clone();
        let driver = Rc::downgrade(self);
        wasm_bindgen_futures::spawn_local(async move {
            let result = post_proto(&url, &token, &body).await;
            let Some(driver) = driver.upgrade() else {
                return;
            };
            let channel_id = fetch.channel_id;
            driver.post(match result {
                Ok(body) => Input::ChangesLoaded { channel_id, body },
                // Нет доступа или канала — повтор не поможет; остальное — временное.
                Err(status) => Input::ChangesFailed {
                    channel_id,
                    permanent: matches!(status, Some(401 | 403 | 404)),
                },
            });
        });
    }

    fn emit(&self, event: Event) {
        let object = Object::new();
        let set = |key: &str, value: &JsValue| {
            let _ = Reflect::set(&object, &JsValue::from_str(key), value);
        };
        match event {
            Event::State(state) => {
                set("type", &"state".into());
                set("state", &state_name(state).into());
            }
            Event::Frame(bytes) => {
                set("type", &"frame".into());
                set("bytes", &Uint8Array::from(bytes.as_slice()).into());
            }
            Event::Changes {
                guild_id,
                channel_id,
                body,
            } => {
                set("type", &"changes".into());
                set("guildId", &BigInt::from(guild_id).into());
                set("channelId", &BigInt::from(channel_id).into());
                set("bytes", &Uint8Array::from(body.as_slice()).into());
            }
            Event::Fatal { code } => {
                set("type", &"fatal".into());
                set("code", &JsValue::from(code));
            }
        }
        // Ошибка обработчика интерфейса — его забота; ядро продолжает.
        let _ = self.on_event.call1(&JsValue::NULL, &object);
    }

    fn shutdown(&self) {
        if let Some(socket) = self.io.borrow_mut().socket.take() {
            detach(&socket);
            let _ = socket.close_with_code(1000);
        }
        let mut io = self.io.borrow_mut();
        for (_, (_, id)) in io.timers.drain() {
            clear_timeout(id);
        }
        io.labels.clear();
    }
}

/// Основной или запасной сокет (Р141).
#[derive(Clone, Copy)]
enum Line {
    Main,
    Spare,
}

fn send(socket: Option<&WebSocket>, bytes: &[u8]) {
    if let Some(socket) = socket {
        let _ = socket.send_with_u8_array(bytes);
    }
}

fn close(socket: Option<WebSocket>, code: u16) {
    if let Some(socket) = socket {
        detach(&socket);
        let _ = socket.close_with_code(code);
    }
}

fn detach(socket: &WebSocket) {
    socket.set_onopen(None);
    socket.set_onmessage(None);
    socket.set_onclose(None);
}

fn state_name(state: State) -> &'static str {
    match state {
        State::Disconnected => "disconnected",
        State::Connecting => "connecting",
        State::Connected => "connected",
        State::Reconnecting => "reconnecting",
    }
}

async fn post_proto(url: &str, token: &str, body: &[u8]) -> Result<Vec<u8>, FetchError> {
    let network = |_: JsValue| None;
    let headers = Headers::new().map_err(network)?;
    headers
        .set("content-type", "application/proto")
        .map_err(network)?;
    headers
        .set("authorization", &format!("Bearer {token}"))
        .map_err(network)?;
    let controller = AbortController::new().map_err(network)?;
    let init = RequestInit::new();
    init.set_method("POST");
    init.set_headers(&headers);
    init.set_body(&Uint8Array::from(body).into());
    init.set_signal(Some(&controller.signal()));
    // Замыкание освобождается, когда срабатывает; прерывание после ответа ничего не делает.
    set_timeout_once(
        &Closure::once_into_js(move || controller.abort()),
        FETCH_TIMEOUT_MS,
    );
    let request = Request::new_with_str_and_init(url, &init).map_err(network)?;
    let response: Response = JsFuture::from(fetch_request(&request))
        .await
        .and_then(|value| value.dyn_into())
        .map_err(network)?;
    if !response.ok() {
        return Err(Some(response.status()));
    }
    let buffer: ArrayBuffer = JsFuture::from(response.array_buffer().map_err(network)?)
        .await
        .and_then(|value| value.dyn_into())
        .map_err(network)?;
    Ok(Uint8Array::new(&buffer).to_vec())
}

/// Загрузка большого файла для воркера загрузок (Р304): планировщик и проверка ответов узла — см.
/// `download::Download`. Байтовые смещения — числа JS (до 2^53).
#[wasm_bindgen]
pub struct DownloadCore {
    inner: crate::download::Download,
}

#[wasm_bindgen]
impl DownloadCore {
    #[wasm_bindgen(constructor)]
    pub fn new(
        root: &[u8],
        size: f64,
        snapshot: Option<Vec<u8>>,
        now: f64,
    ) -> Result<DownloadCore, JsError> {
        crate::download::Download::new(root, size as u64, snapshot.as_deref(), now as u64)
            .map(|inner| DownloadCore { inner })
            .map_err(|reason| JsError::new(&reason))
    }

    #[wasm_bindgen(js_name = addSource)]
    pub fn add_source(&mut self, source: u32, now: f64) {
        self.inner.add_source(source, now as u64);
    }

    pub fn tick(&mut self, now: f64) {
        self.inner.tick(now as u64);
    }

    /// Шаги: `{kind: 'request' | 'shorten' | 'done' | 'give_up', source?, start?, end?}`.
    pub fn poll(&mut self) -> js_sys::Array {
        let steps = js_sys::Array::new();
        for step in self.inner.poll() {
            let item = Object::new();
            let set = |key: &str, value: JsValue| {
                let _ = Reflect::set(&item, &JsValue::from_str(key), &value);
            };
            match step {
                crate::download::Step::Request { source, start, end } => {
                    set("kind", "request".into());
                    set("source", source.into());
                    set("start", (start as f64).into());
                    set("end", (end as f64).into());
                }
                crate::download::Step::Shorten { source, end } => {
                    set("kind", "shorten".into());
                    set("source", source.into());
                    set("end", (end as f64).into());
                }
                crate::download::Step::Done => set("kind", "done".into()),
                crate::download::Step::GiveUp => set("kind", "give_up".into()),
            }
            steps.push(&item);
        }
        steps
    }

    /// Ещё байты ответа источника: проверенные группы `[{offset, data}]` — записать с их смещений.
    /// Ошибка — байты не те: запрос оборвать, остаток попросится снова.
    pub fn receive(
        &mut self,
        source: u32,
        bytes: &[u8],
        now: f64,
    ) -> Result<js_sys::Array, JsError> {
        let pieces = self
            .inner
            .receive(source, bytes, now as u64)
            .map_err(|reason| JsError::new(&reason))?;
        let out = js_sys::Array::new();
        for piece in pieces {
            let item = Object::new();
            let _ = Reflect::set(&item, &"offset".into(), &(piece.offset as f64).into());
            let _ = Reflect::set(
                &item,
                &"data".into(),
                &js_sys::Uint8Array::from(piece.data.as_slice()),
            );
            out.push(&item);
        }
        Ok(out)
    }

    /// Ответ источника кончился (и не оборван драйвером).
    pub fn end(&mut self, source: u32, now: f64) {
        self.inner.end(source, now as u64);
    }

    /// Запрос не удался: `kind` — `broken`, `busy` (с `retry_after_ms`) или `refused`.
    pub fn fail(&mut self, source: u32, kind: &str, retry_after_ms: f64, now: f64) {
        let failure = match kind {
            "busy" => crate::download::Failure::Busy {
                retry_after_ms: retry_after_ms as u64,
            },
            "refused" => crate::download::Failure::Refused,
            _ => crate::download::Failure::Broken,
        };
        self.inner.fail(source, failure, now as u64);
    }

    pub fn snapshot(&self) -> Vec<u8> {
        self.inner.snapshot()
    }

    #[wasm_bindgen(js_name = verifiedBytes)]
    pub fn verified_bytes(&self) -> f64 {
        self.inner.verified_bytes() as f64
    }

    pub fn size(&self) -> f64 {
        self.inner.size() as f64
    }
}

/// Доказывает ли ответ узла Kitsunebi `…/size-proof`, что файл с этим адресом такого размера (Р303).
#[wasm_bindgen(js_name = verifySize)]
pub fn verify_size(root: &[u8], size: u64, proof: &[u8]) -> bool {
    crate::files::verify_size(root, size, proof)
}

/// Проверить ответ узла Kitsunebi `…/verified` на запрос байтов `start..end` по адресу файла
/// (Р301): данные целых групп по 16 КиБ или ошибка — байты не те.
#[wasm_bindgen(js_name = verifyRange)]
pub fn verify_range(
    root: &[u8],
    size: u64,
    start: u64,
    end: u64,
    encoded: &[u8],
) -> Result<Vec<u8>, JsError> {
    crate::files::verify_range(root, size, start, end, encoded)
        .map_err(|reason| JsError::new(&reason))
}

/// BLAKE3 файла (Ш6б, Р214) — тот же адрес, что у Kitsunebi: до загрузки большого файла клиент
/// спрашивает узел, нет ли его уже в неймспейсе. Байты подаются частями — файл не читается целиком.
#[wasm_bindgen]
pub struct Blake3 {
    hasher: blake3::Hasher,
}

#[wasm_bindgen]
impl Blake3 {
    #[wasm_bindgen(constructor)]
    pub fn new() -> Blake3 {
        Blake3 {
            hasher: blake3::Hasher::new(),
        }
    }

    pub fn update(&mut self, data: &[u8]) {
        self.hasher.update(data);
    }

    /// 32 байта.
    pub fn finalize(&self) -> Vec<u8> {
        self.hasher.finalize().as_bytes().to_vec()
    }
}

impl Default for Blake3 {
    fn default() -> Self {
        Self::new()
    }
}

// --- Релизы публичных неймспейсов (Р307, `kitsunebi_core::release`) ---

/// Проверить подпись указателя релиза ключом из его `iss`:
/// `{issuer, namespace, name, seq, manifest: Uint8Array | null, issuedAt}`. Доверять ли издателю —
/// решает вызывающий. Ошибка — подпись или поля не те.
#[wasm_bindgen(js_name = verifyReleasePointer)]
pub fn verify_release_pointer(token: &str) -> Result<Object, JsError> {
    let pointer = kitsunebi_core::release::Pointer::verify(token).map_err(|e| JsError::new(&e))?;
    let out = Object::new();
    let _ = Reflect::set(&out, &"issuer".into(), &pointer.issuer.into());
    let _ = Reflect::set(&out, &"namespace".into(), &pointer.namespace.into());
    let _ = Reflect::set(&out, &"name".into(), &pointer.name.into());
    let _ = Reflect::set(&out, &"seq".into(), &(pointer.seq as f64).into());
    let manifest: JsValue = match pointer.manifest {
        Some(hash) => Uint8Array::from(hash.as_slice()).into(),
        None => JsValue::NULL,
    };
    let _ = Reflect::set(&out, &"manifest".into(), &manifest);
    let _ = Reflect::set(&out, &"issuedAt".into(), &(pointer.issued_at as f64).into());
    Ok(out)
}

/// Проверить подпись списка источников неймспейса (В3) ключом из его `iss`:
/// `{issuer, namespace, sources: [адрес], seq}`. Доверять ли издателю — решает вызывающий.
#[wasm_bindgen(js_name = verifyReleaseSources)]
pub fn verify_release_sources(token: &str) -> Result<Object, JsError> {
    let sources = kitsunebi_core::release::Sources::verify(token).map_err(|e| JsError::new(&e))?;
    let out = Object::new();
    let _ = Reflect::set(&out, &"issuer".into(), &sources.issuer.into());
    let _ = Reflect::set(&out, &"namespace".into(), &sources.namespace.into());
    let list = js_sys::Array::new();
    for source in sources.sources {
        list.push(&source.into());
    }
    let _ = Reflect::set(&out, &"sources".into(), &list);
    let _ = Reflect::set(&out, &"seq".into(), &(sources.seq as f64).into());
    Ok(out)
}

/// Разобрать и проверить манифест версии релиза: пути не выводят за пределы релиза.
/// `{name, version, notes, files: [{path, blake3: Uint8Array, size}], includes: [Uint8Array]}`.
#[wasm_bindgen(js_name = parseReleaseManifest)]
pub fn parse_release_manifest(bytes: &[u8]) -> Result<Object, JsError> {
    let manifest = kitsunebi_core::release::Manifest::parse(bytes).map_err(|e| JsError::new(&e))?;
    let out = Object::new();
    let _ = Reflect::set(&out, &"name".into(), &manifest.name.into());
    let _ = Reflect::set(&out, &"version".into(), &manifest.version.into());
    let _ = Reflect::set(&out, &"notes".into(), &manifest.notes.into());
    let files = js_sys::Array::new();
    for file in manifest.files {
        let item = Object::new();
        let _ = Reflect::set(&item, &"path".into(), &file.path.into());
        let _ = Reflect::set(
            &item,
            &"blake3".into(),
            &Uint8Array::from(file.blake3.as_slice()),
        );
        let _ = Reflect::set(&item, &"size".into(), &(file.size as f64).into());
        files.push(&item);
    }
    let _ = Reflect::set(&out, &"files".into(), &files);
    let includes = js_sys::Array::new();
    for hash in manifest.includes {
        includes.push(&Uint8Array::from(hash.as_slice()));
    }
    let _ = Reflect::set(&out, &"includes".into(), &includes);
    Ok(out)
}

/// Шлюз сессии инстанса для интерфейса.
#[wasm_bindgen]
pub struct GatewayCore {
    driver: Rc<Driver>,
}

#[wasm_bindgen]
impl GatewayCore {
    /// `gatewayUrl` — `ws(s)://…/gateway`; `rpcBaseUrl` — адрес инстанса без `/rpc`;
    /// `clientInfo` — байты `common.v1.ClientInfo`; `status` — `gateway.v1.PresenceStatus`.
    #[wasm_bindgen(constructor)]
    pub fn new(
        gateway_url: String,
        rpc_base_url: String,
        token: String,
        client_info: &[u8],
        status: i32,
        on_event: Function,
    ) -> Result<GatewayCore, JsError> {
        let client =
            ClientInfo::decode(client_info).map_err(|error| JsError::new(&error.to_string()))?;
        let seed = (js_sys::Math::random() * u64::MAX as f64) as u64;
        let gateway = Gateway::new(Config {
            token: token.clone(),
            client,
            status,
            seed,
        });
        let driver = Rc::new(Driver {
            gateway: RefCell::new(gateway),
            io: RefCell::new(Io::default()),
            queue: RefCell::new(VecDeque::new()),
            busy: Cell::new(false),
            callbacks: RefCell::new(None),
            gateway_url,
            rpc_base_url,
            token,
            on_event,
        });
        *driver.callbacks.borrow_mut() = Some(callbacks(Rc::downgrade(&driver)));
        Ok(GatewayCore { driver })
    }

    pub fn start(&self) {
        self.driver.post(Input::Start);
    }

    pub fn stop(&self) {
        self.driver.post(Input::Stop);
    }

    /// Сеть сменилась (`network`) или приложение вышло на экран.
    pub fn wake(&self, network: bool) {
        self.driver.post(Input::Wake { network });
    }

    /// Режим и фокус (Р367): пассивный ли режим, открытое сообщество (0 — личные или ничего) и каналы
    /// (до 4). До `start` — режим первой сессии.
    pub fn focus(&self, passive: bool, guild_id: u64, channel_ids: Vec<u64>) {
        self.driver.post(Input::Focus(Focus {
            passive,
            guild_id,
            channel_ids,
        }));
    }

    /// Кадр интерфейса — байты `gateway.v1.ClientFrame`: «печатает…», присутствие, участники.
    #[wasm_bindgen(js_name = sendFrame)]
    pub fn send_frame(&self, frame: &[u8]) {
        self.driver.post(Input::Send(frame.to_vec()));
    }

    /// Прочитано до сообщения: ядро сливает подтверждения и шлёт мутацию `AckRead` не чаще раза
    /// в 3 с на канал, при выходе — сразу.
    #[wasm_bindgen(js_name = ackRead)]
    pub fn ack_read(&self, channel_id: u64, message_id: u64) {
        self.driver.post(Input::AckRead {
            channel_id,
            message_id,
        });
    }

    /// Мутация (Ш5.3г): `field` — номер вида в `gateway.v1.Mutation.kind`, `payload` — байты
    /// запроса команды. Возвращает id мутации; ответ придёт кадром `MutationResult` с этим id.
    pub fn mutate(&self, field: u32, payload: &[u8]) -> u64 {
        // Случайный ключ идемпотентности: Math.random хватает — нужна неповторимость, не тайна.
        let half = |r: f64| (r * f64::from(u32::MAX)) as u64;
        let id = (half(js_sys::Math::random()) << 32) | half(js_sys::Math::random());
        self.driver.post(Input::Mutate {
            id,
            field,
            payload: payload.to_vec(),
        });
        id
    }

    /// Загружена история канала; `pts` — из `GetHistoryResponse.state`.
    #[wasm_bindgen(js_name = historyLoaded)]
    pub fn history_loaded(&self, guild_id: u64, channel_id: u64, pts: u64) {
        self.driver.post(Input::HistoryLoaded {
            guild_id,
            channel_id,
            pts,
        });
    }

    /// Трафик шлюза с создания ядра (Р367): по пять чисел на вид — направление (0 — кадры сервера,
    /// 1 — кадры клиента), номер поля `kind` кадра, номер вида в `gateway.v1.Event` (у прочих кадров 0),
    /// число кадров, байты. Оба номера 0 — кадр не разобрался.
    pub fn traffic(&self) -> Vec<f64> {
        let gateway = self.driver.gateway.borrow();
        let mut out = Vec::new();
        for (direction, kind, tally) in gateway.traffic().tallies() {
            out.extend([
                f64::from(u8::from(direction == Direction::Out)),
                f64::from(kind.frame),
                f64::from(kind.event),
                tally.frames as f64,
                tally.bytes as f64,
            ]);
        }
        out
    }
}

impl Drop for GatewayCore {
    fn drop(&mut self) {
        self.driver.shutdown();
        // Замыкания держат слабую ссылку на драйвер; разрываем и её.
        self.driver.callbacks.borrow_mut().take();
    }
}

fn callbacks(driver: Weak<Driver>) -> Callbacks {
    let open = {
        let driver = driver.clone();
        Closure::new(move |event: web_sys::Event| {
            let Some(driver) = driver.upgrade() else {
                return;
            };
            match driver.line(&event) {
                Some(Line::Main) => driver.post(Input::Opened),
                Some(Line::Spare) => driver.post(Input::SpareOpened),
                None => {}
            }
        })
    };
    let message = {
        let driver = driver.clone();
        Closure::new(move |event: MessageEvent| {
            let Some(driver) = driver.upgrade() else {
                return;
            };
            // Текстовые кадры шлюз не использует; их байты шлюз всё равно отвергнет как неразобранные.
            let bytes = match event.data().dyn_into::<ArrayBuffer>() {
                Ok(buffer) => Uint8Array::new(&buffer).to_vec(),
                Err(_) => Vec::new(),
            };
            match driver.line(&event) {
                Some(Line::Main) => driver.post(Input::Frame(bytes)),
                Some(Line::Spare) => driver.post(Input::SpareFrame(bytes)),
                None => {}
            }
        })
    };
    let close = {
        let driver = driver.clone();
        Closure::new(move |event: CloseEvent| {
            let Some(driver) = driver.upgrade() else {
                return;
            };
            match driver.line(&event) {
                Some(Line::Main) => {
                    driver.io.borrow_mut().socket = None;
                    driver.post(Input::Closed { code: event.code() });
                }
                Some(Line::Spare) => {
                    driver.io.borrow_mut().spare = None;
                    driver.post(Input::SpareClosed);
                }
                None => {}
            }
        })
    };
    let timer = Closure::new(move |label: u32| {
        if let Some(driver) = driver.upgrade() {
            driver.timer_fired(label);
        }
    });
    Callbacks {
        open,
        message,
        close,
        timer,
    }
}
