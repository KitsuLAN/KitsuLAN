// SPDX-License-Identifier: AGPL-3.0-or-later
//! Мост WebAuthn (Р315, Р331). В окне приложения ключа доступа нет: страница клиента —
//! `tauri://localhost`, а ключ привязан к имени сервера. Ключ спрашивает системный браузер на странице
//! сервера `/passkey`; ответ он отдаёт сюда — на одноразовый адрес `127.0.0.1` со случайным портом и
//! меткой, как вход приложений по RFC 8252.
//!
//! Запрос — после `#` в адресе страницы (на сервер он не уходит): base64url от JSON
//! `{v: 1, kind, options, port, state, expires}`. Страница переходит на
//! `http://127.0.0.1:<port>/passkey?state=…&r=<base64url от JSON ответа>`; здесь проверяется метка, и
//! браузер уходит обратно на страницу с `#done` — ответа в его истории не остаётся. Подпись ключа
//! проверит ядро обычной командой, с которой придёт клиент.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::Value;
use tauri::Url;

/// Срок, если клиент не передал свой: столько живёт вызов ядра.
const DEFAULT_TIMEOUT: Duration = Duration::from_secs(300);
const MAX_TIMEOUT: Duration = Duration::from_secs(600);
/// Заголовок запроса браузера больше не бывает: ответ ключа — около килобайта.
const MAX_REQUEST: usize = 32 * 1024;
const POLL: Duration = Duration::from_millis(100);
const READ_TIMEOUT: Duration = Duration::from_secs(5);

/// Чем кончилась церемония — для клиента: строкой-кодом.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Failure {
    /// Человек отменил в приложении, или началась новая церемония.
    Cancelled,
    /// Срок вышел, ответа нет.
    Expired,
    /// Неверный запрос клиента: адрес страницы, вид, варианты.
    Invalid,
    /// Ответ пришёл с верной меткой, но не разбирается.
    BadAnswer,
    /// Порт не открылся или браузер не запустился.
    Io,
}

impl Failure {
    pub fn code(self) -> &'static str {
        match self {
            Failure::Cancelled => "cancelled",
            Failure::Expired => "expired",
            Failure::Invalid => "invalid",
            Failure::BadAnswer => "bad_answer",
            Failure::Io => "io",
        }
    }
}

/// Идущая церемония: одна на приложение. Новая отменяет прежнюю.
struct Current {
    id: u64,
    cancel: Arc<AtomicBool>,
    url: Url,
}

#[derive(Default)]
pub struct Bridge {
    next: AtomicU64,
    current: Mutex<Option<Current>>,
}

/// Подготовленная церемония: порт уже открыт, адрес страницы собран.
pub struct Prepared {
    pub id: u64,
    pub url: Url,
    listener: TcpListener,
    state: String,
    done: Url,
    deadline: Instant,
    cancel: Arc<AtomicBool>,
}

impl Bridge {
    /// Открыть порт и собрать адрес страницы. `page` — адрес `/passkey` сервера, `kind` — `get` или
    /// `create`, `options` — варианты WebAuthn в JSON (`@simplewebauthn/browser`).
    pub fn prepare(&self, page: &str, kind: &str, options: Value) -> Result<Prepared, Failure> {
        let page = page_url(page)?;
        if kind != "get" && kind != "create" || !options.is_object() {
            return Err(Failure::Invalid);
        }
        let timeout = options
            .get("timeout")
            .and_then(Value::as_u64)
            .map_or(DEFAULT_TIMEOUT, Duration::from_millis)
            .min(MAX_TIMEOUT);
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).map_err(|_| Failure::Io)?;
        listener.set_nonblocking(true).map_err(|_| Failure::Io)?;
        let port = listener.local_addr().map_err(|_| Failure::Io)?.port();
        let state = random_state().ok_or(Failure::Io)?;
        let expires = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |now| (now + timeout).as_millis() as u64);
        let request = serde_json::json!({
            "v": 1,
            "kind": kind,
            "options": options,
            "port": port,
            "state": state,
            "expires": expires,
        });
        let mut url = page.clone();
        url.set_fragment(Some(&URL_SAFE_NO_PAD.encode(request.to_string())));
        let mut done = page;
        done.set_fragment(Some("done"));

        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let cancel = Arc::new(AtomicBool::new(false));
        let previous = self.current.lock().unwrap().replace(Current {
            id,
            cancel: cancel.clone(),
            url: url.clone(),
        });
        if let Some(previous) = previous {
            previous.cancel.store(true, Ordering::Relaxed);
        }
        Ok(Prepared {
            id,
            url,
            listener,
            state,
            done,
            deadline: Instant::now() + timeout,
            cancel,
        })
    }

    /// Отменить идущую церемонию.
    pub fn cancel(&self) {
        if let Some(current) = self.current.lock().unwrap().take() {
            current.cancel.store(true, Ordering::Relaxed);
        }
    }

    /// Адрес страницы идущей церемонии — открыть браузер ещё раз.
    pub fn current_url(&self) -> Option<Url> {
        self.current
            .lock()
            .unwrap()
            .as_ref()
            .map(|current| current.url.clone())
    }

    /// Церемония `id` кончилась — забыть её, если она всё ещё текущая.
    pub fn finish(&self, id: u64) {
        let mut current = self.current.lock().unwrap();
        if current.as_ref().is_some_and(|current| current.id == id) {
            *current = None;
        }
    }
}

/// Адрес страницы ключа: http или https, путь `/passkey`, без логина, запроса и `#`.
fn page_url(page: &str) -> Result<Url, Failure> {
    let url = Url::parse(page).map_err(|_| Failure::Invalid)?;
    let plain = url.username().is_empty()
        && url.password().is_none()
        && url.query().is_none()
        && url.fragment().is_none();
    if !matches!(url.scheme(), "http" | "https") || url.host().is_none() || !plain {
        return Err(Failure::Invalid);
    }
    if url.path() != "/passkey" && !url.path().ends_with("/passkey") {
        return Err(Failure::Invalid);
    }
    Ok(url)
}

fn random_state() -> Option<String> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).ok()?;
    Some(URL_SAFE_NO_PAD.encode(bytes))
}

impl Prepared {
    /// Ждать ответ браузера: до срока, отмены или ответа с верной меткой. Каждый запрос на порт —
    /// в своём потоке: пустое соединение браузера (предварительное) не задерживает настоящее. Чужие
    /// запросы получают 404 и ожидание не прерывают.
    pub fn wait(self) -> Result<Value, Failure> {
        let (sender, receiver) = mpsc::channel();
        let check = Arc::new(Check {
            state: self.state,
            done: self.done,
        });
        loop {
            if self.cancel.load(Ordering::Relaxed) {
                return Err(Failure::Cancelled);
            }
            if Instant::now() >= self.deadline {
                return Err(Failure::Expired);
            }
            if let Ok(outcome) = receiver.try_recv() {
                return outcome;
            }
            match self.listener.accept() {
                Ok((stream, _)) => {
                    let (check, sender) = (check.clone(), sender.clone());
                    std::thread::spawn(move || {
                        if let Some(outcome) = check.serve(stream) {
                            let _ = sender.send(outcome);
                        }
                    });
                }
                Err(_) => std::thread::sleep(POLL),
            }
        }
    }
}

/// Что проверяет запрос браузера: метка и куда вернуть браузер.
struct Check {
    state: String,
    done: Url,
}

impl Check {
    /// Один запрос браузера: ответ ключа с верной меткой — `Some(Ok)`, неразборчивый — `Some(Err)`;
    /// иное — 404 или 400 и `None`.
    fn serve(&self, mut stream: TcpStream) -> Option<Result<Value, Failure>> {
        let _ = stream.set_nonblocking(false);
        let _ = stream.set_read_timeout(Some(READ_TIMEOUT));
        let Some(target) = read_target(&mut stream) else {
            respond(&mut stream, "400 Bad Request", None);
            return None;
        };
        let Some(query) = target.strip_prefix("/passkey?") else {
            respond(&mut stream, "404 Not Found", None);
            return None;
        };
        let mut state = None;
        let mut answer = None;
        for (key, value) in url::form_urlencoded::parse(query.as_bytes()) {
            match key.as_ref() {
                "state" => state = Some(value.into_owned()),
                "r" => answer = Some(value.into_owned()),
                _ => {}
            }
        }
        if !state.is_some_and(|state| same(state.as_bytes(), self.state.as_bytes())) {
            respond(&mut stream, "404 Not Found", None);
            return None;
        }
        let answer = answer
            .and_then(|answer| URL_SAFE_NO_PAD.decode(answer).ok())
            .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
            .filter(Value::is_object);
        match answer {
            Some(answer) => {
                respond(&mut stream, "303 See Other", Some(self.done.as_str()));
                Some(Ok(answer))
            }
            None => {
                respond(&mut stream, "400 Bad Request", None);
                Some(Err(Failure::BadAnswer))
            }
        }
    }
}

/// Цель первой строки запроса `GET <цель> HTTP/1.x`; только GET.
fn read_target(stream: &mut TcpStream) -> Option<String> {
    let mut buffer = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];
    while !buffer.windows(4).any(|window| window == b"\r\n\r\n") {
        if buffer.len() >= MAX_REQUEST {
            return None;
        }
        let read = stream.read(&mut chunk).ok()?;
        if read == 0 {
            break;
        }
        buffer.extend_from_slice(&chunk[..read]);
    }
    let head = std::str::from_utf8(&buffer).ok()?;
    let mut parts = head.lines().next()?.split(' ');
    let (method, target, version) = (parts.next()?, parts.next()?, parts.next()?);
    (method == "GET" && version.starts_with("HTTP/1.")).then(|| target.to_owned())
}

fn respond(stream: &mut TcpStream, status: &str, location: Option<&str>) {
    let location = location.map_or(String::new(), |location| {
        format!("Location: {location}\r\n")
    });
    let response = format!(
        "HTTP/1.1 {status}\r\n{location}Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n\
         Content-Length: 0\r\nConnection: close\r\n\r\n"
    );
    let _ = stream.write_all(response.as_bytes());
    let _ = stream.flush();
}

/// Сравнение меток за время, не зависящее от совпавшего начала.
fn same(left: &[u8], right: &[u8]) -> bool {
    left.len() == right.len()
        && left
            .iter()
            .zip(right)
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn options() -> Value {
        serde_json::json!({"challenge": "AAAA", "rpId": "localhost", "timeout": 60_000})
    }

    fn request(prepared: &Prepared) -> Value {
        let fragment = prepared.url.fragment().unwrap();
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(fragment).unwrap()).unwrap()
    }

    /// Запрос браузера на порт церемонии; ответ — строка статуса и заголовки.
    fn send(port: u16, target: &str) -> String {
        let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).unwrap();
        write!(stream, "GET {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n").unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).unwrap();
        response
    }

    fn encode(answer: &Value) -> String {
        URL_SAFE_NO_PAD.encode(answer.to_string())
    }

    #[test]
    fn page_address_is_checked() {
        let bridge = Bridge::default();
        for page in [
            "tauri://localhost/passkey",
            "https://example.org/other",
            "https://example.org/passkey?x=1",
            "https://example.org/passkey#x",
            "https://user@example.org/passkey",
            "not a url",
        ] {
            assert_eq!(
                bridge.prepare(page, "get", options()).err(),
                Some(Failure::Invalid),
                "{page}"
            );
        }
        assert_eq!(
            bridge
                .prepare("https://example.org/passkey", "sign", options())
                .err(),
            Some(Failure::Invalid)
        );
        assert_eq!(
            bridge
                .prepare("https://example.org/passkey", "get", Value::Null)
                .err(),
            Some(Failure::Invalid)
        );
    }

    #[test]
    fn request_goes_after_hash() {
        let bridge = Bridge::default();
        let prepared = bridge
            .prepare("http://localhost:4100/passkey", "create", options())
            .unwrap();
        assert_eq!(prepared.url.path(), "/passkey");
        assert!(prepared.url.query().is_none());
        let request = request(&prepared);
        assert_eq!(request["v"], 1);
        assert_eq!(request["kind"], "create");
        assert_eq!(request["options"], options());
        assert_eq!(
            request["port"],
            prepared.listener.local_addr().unwrap().port()
        );
        assert_eq!(request["state"], prepared.state.as_str());
        assert!(request["state"].as_str().unwrap().len() >= 43);
        assert_eq!(prepared.done.as_str(), "http://localhost:4100/passkey#done");
        assert_eq!(bridge.current_url(), Some(prepared.url.clone()));
    }

    #[test]
    fn answer_with_state_comes_back_and_browser_returns_to_page() {
        let bridge = Bridge::default();
        let prepared = bridge
            .prepare("https://example.org/passkey", "get", options())
            .unwrap();
        let port = prepared.listener.local_addr().unwrap().port();
        let state = prepared.state.clone();
        let waiter = std::thread::spawn(move || prepared.wait());

        // Пустое соединение не задерживает настоящее; чужие запросы ожидание не прерывают.
        let _idle = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).unwrap();
        assert!(send(port, "/favicon.ico").starts_with("HTTP/1.1 404"));
        assert!(send(port, "/passkey?state=wrong&r=e30").starts_with("HTTP/1.1 404"));

        let answer = serde_json::json!({"id": "abc", "response": {"signature": "xyz"}});
        let response = send(
            port,
            &format!("/passkey?state={state}&r={}", encode(&answer)),
        );
        assert!(response.starts_with("HTTP/1.1 303"));
        assert!(response.contains("Location: https://example.org/passkey#done\r\n"));
        assert_eq!(waiter.join().unwrap(), Ok(answer));
    }

    #[test]
    fn unreadable_answer_with_state_fails() {
        let bridge = Bridge::default();
        let prepared = bridge
            .prepare("https://example.org/passkey", "get", options())
            .unwrap();
        let port = prepared.listener.local_addr().unwrap().port();
        let state = prepared.state.clone();
        let waiter = std::thread::spawn(move || prepared.wait());
        assert!(send(port, &format!("/passkey?state={state}&r=%%%")).starts_with("HTTP/1.1 400"));
        assert_eq!(waiter.join().unwrap(), Err(Failure::BadAnswer));
    }

    #[test]
    fn new_ceremony_cancels_previous_and_cancel_stops_wait() {
        let bridge = Bridge::default();
        let first = bridge
            .prepare("https://example.org/passkey", "get", options())
            .unwrap();
        let second = bridge
            .prepare("https://example.org/passkey", "get", options())
            .unwrap();
        assert_eq!(first.wait(), Err(Failure::Cancelled));

        let id = second.id;
        let waiter = std::thread::spawn(move || second.wait());
        bridge.cancel();
        assert_eq!(waiter.join().unwrap(), Err(Failure::Cancelled));
        bridge.finish(id);
        assert_eq!(bridge.current_url(), None);
    }

    #[test]
    fn deadline_ends_wait() {
        let bridge = Bridge::default();
        let options = serde_json::json!({"challenge": "AAAA", "timeout": 200});
        let prepared = bridge
            .prepare("https://example.org/passkey", "get", options)
            .unwrap();
        assert_eq!(prepared.wait(), Err(Failure::Expired));
    }

    #[test]
    fn oversized_or_other_methods_are_refused() {
        let bridge = Bridge::default();
        let prepared = bridge
            .prepare("https://example.org/passkey", "get", options())
            .unwrap();
        let port = prepared.listener.local_addr().unwrap().port();
        let id = prepared.id;
        let waiter = std::thread::spawn(move || prepared.wait());

        let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).unwrap();
        write!(stream, "POST /passkey HTTP/1.1\r\n\r\n").unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).unwrap();
        assert!(response.starts_with("HTTP/1.1 400"));

        let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).unwrap();
        let long = "a".repeat(MAX_REQUEST + 10);
        let _ = write!(stream, "GET /passkey?{long} HTTP/1.1\r\n");
        let mut response = String::new();
        let _ = stream.read_to_string(&mut response);
        assert!(response.is_empty() || response.starts_with("HTTP/1.1 400"));

        bridge.cancel();
        assert_eq!(waiter.join().unwrap(), Err(Failure::Cancelled));
        bridge.finish(id);
    }

    #[test]
    fn same_compares_whole_value() {
        assert!(same(b"abc", b"abc"));
        assert!(!same(b"abc", b"abd"));
        assert!(!same(b"abc", b"ab"));
    }
}
