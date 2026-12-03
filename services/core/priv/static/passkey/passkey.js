// SPDX-License-Identifier: AGPL-3.0-or-later
// Страница ключа доступа (мост WebAuthn, Р315, Р331, Р334). Два пути ответа:
//
// - Локальный (Р331): приложение Tauri открывает страницу в системном браузере с запросом после `#`:
//   base64url от JSON {v: 1, kind: "get" | "create", options, port, state, expires}; `options` — как у
//   `@simplewebauthn/browser` (байты — base64url). Ответ ключа уходит только на
//   http://127.0.0.1:<port> — приложению на этом же компьютере; оно отвечает переходом сюда же с `#done`.
// - Через ядро (Р334): `/passkey?relay=<код>` на любом устройстве. Варианты и кто просит — в
//   `data-relay` от сервера; ответ ключа — командой `CompletePasskeyRelay` (protobuf: Connect в ядре
//   понимает только его), приложение заберёт его опросом.
(() => {
  const root = document.getElementById("passkey");
  if (!root) return;
  const texts = JSON.parse(root.dataset.texts || "{}");
  const intro = document.getElementById("intro");
  const from = document.getElementById("from");
  const warning = document.getElementById("warning");
  const hint = document.getElementById("hint");
  const status = document.getElementById("status");
  const button = document.getElementById("continue");

  const show = (element, text) => {
    element.textContent = text;
    element.hidden = false;
  };
  const say = (text, error = false) => {
    show(status, text);
    status.classList.toggle("error", error);
  };
  const fill = (template, values) =>
    Object.entries(values).reduce((text, [key, value]) => text.replace(`{${key}}`, value), template);

  const fromB64 = (value) => {
    const base64 = value.replace(/-/g, "+").replace(/_/g, "/");
    const binary = atob(base64 + "=".repeat((4 - (base64.length % 4)) % 4));
    return Uint8Array.from(binary, (char) => char.charCodeAt(0));
  };
  const toB64 = (buffer) => {
    let binary = "";
    for (const byte of new Uint8Array(buffer)) binary += String.fromCharCode(byte);
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  };
  const credentialIds = (list) =>
    (list || []).map((credential) => ({...credential, id: fromB64(credential.id)}));

  // Ответ у приложения: оно вернуло браузер сюда с `#done` — новой загрузкой или сменой `#`.
  const showDone = (text = texts.done) => {
    intro.textContent = text;
    for (const element of [from, warning, hint, status, button]) element.hidden = true;
  };
  window.addEventListener("hashchange", () => {
    if (location.hash === "#done") showDone();
  });

  // --- Ключ ---

  const ceremony = (kind, options) =>
    kind === "create"
      ? navigator.credentials.create({
          publicKey: {
            ...options,
            challenge: fromB64(options.challenge),
            user: {...options.user, id: fromB64(options.user.id)},
            excludeCredentials: credentialIds(options.excludeCredentials),
          },
        })
      : navigator.credentials.get({
          publicKey: {
            ...options,
            challenge: fromB64(options.challenge),
            allowCredentials: credentialIds(options.allowCredentials),
          },
        });

  // Ответ ключа в JSON `@simplewebauthn/browser` — для приложения по локальному адресу.
  const credentialJson = (kind, credential) => {
    const response = credential.response;
    const common = {
      id: credential.id,
      rawId: toB64(credential.rawId),
      type: credential.type,
      authenticatorAttachment: credential.authenticatorAttachment ?? undefined,
      clientExtensionResults: credential.getClientExtensionResults(),
    };
    if (kind === "create") {
      return {
        ...common,
        response: {
          clientDataJSON: toB64(response.clientDataJSON),
          attestationObject: toB64(response.attestationObject),
          transports: typeof response.getTransports === "function" ? response.getTransports() : [],
        },
      };
    }
    return {
      ...common,
      response: {
        clientDataJSON: toB64(response.clientDataJSON),
        authenticatorData: toB64(response.authenticatorData),
        signature: toB64(response.signature),
        userHandle: response.userHandle ? toB64(response.userHandle) : undefined,
      },
    };
  };

  // --- Protobuf для `CompletePasskeyRelay`: только запись строк, байтов и вложенных сообщений ---

  const encoder = new TextEncoder();
  const varint = (value) => {
    const out = [];
    while (value > 0x7f) {
      out.push((value & 0x7f) | 0x80);
      value >>>= 7;
    }
    out.push(value);
    return out;
  };
  // Поле с длиной (wire type 2): строка, байты или сообщение. Пустое не пишется — как в proto3.
  const field = (number, value) => {
    const bytes = typeof value === "string" ? encoder.encode(value) : new Uint8Array(value);
    if (bytes.length === 0) return [];
    return [...varint((number << 3) | 2), ...varint(bytes.length), ...bytes];
  };
  const message = (...fields) => new Uint8Array(fields.flat());

  // `CompletePasskeyRelayRequest`: 1 — код; 2 — `PasskeyAssertion`, 3 — `PasskeyAttestation`.
  const completeRequest = (code, kind, challenge, credential) => {
    const response = credential.response;
    if (kind === "create") {
      const transports = typeof response.getTransports === "function" ? response.getTransports() : [];
      const attestation = message(
        field(1, challenge),
        field(2, credential.rawId),
        field(3, response.clientDataJSON),
        field(4, response.attestationObject),
        ...transports.map((transport) => field(5, transport)),
      );
      return message(field(1, code), field(3, attestation));
    }
    const assertion = message(
      field(1, challenge),
      field(2, credential.rawId),
      field(3, response.clientDataJSON),
      field(4, response.authenticatorData),
      field(5, response.signature),
      field(6, response.userHandle ?? new ArrayBuffer(0)),
    );
    return message(field(1, code), field(2, assertion));
  };

  const errorText = (error) => {
    switch (error?.name) {
      case "NotAllowedError":
      case "AbortError":
        return texts.cancelled;
      case "InvalidStateError":
        return texts.exists;
      case "SecurityError":
        return texts.wrong_site;
      case "NotSupportedError":
        return texts.unsupported;
      default:
        return fill(texts.failed, {error: error?.name || String(error)});
    }
  };

  // Кнопка «Продолжить»: ключ, затем `finish(credential)`; срок — `expires` (мс), ошибка — снова кнопка.
  const run = ({kind, options, expires, finish}) => {
    const expired = () => typeof expires === "number" && Date.now() > expires;
    const stop = (text) => {
      button.hidden = true;
      say(text, true);
    };
    button.hidden = false;
    button.addEventListener("click", async () => {
      if (expired()) return stop(texts.expired);
      button.disabled = true;
      say(texts.waiting);
      try {
        const credential = await ceremony(kind, options);
        if (expired()) return stop(texts.expired);
        button.hidden = true;
        await finish(credential);
      } catch (error) {
        say(error?.relayText ?? errorText(error), true);
        button.textContent = texts.retry;
        button.disabled = false;
        button.hidden = false;
      }
    });
  };

  const introFor = (kind, options, prefix) => {
    if (kind === "create") return fill(texts[`${prefix}create`], {name: options.user?.name ?? ""});
    return (options.allowCredentials || []).length > 0 ? texts[`${prefix}confirm`] : texts[`${prefix}login`];
  };

  // --- Какой путь ---

  if (location.hash === "#done") return showDone();
  if (root.dataset.available !== "true") {
    intro.textContent = texts.unavailable;
    return;
  }
  const supported = typeof window.PublicKeyCredential === "function" && navigator.credentials;

  // Через ядро (Р334).
  const relayError = root.dataset.relayError;
  if (relayError) {
    intro.textContent = relayError === "limited" ? texts.relay_limited : texts.relay_gone;
    return;
  }
  if (root.dataset.relay) {
    const relay = JSON.parse(root.dataset.relay);
    const kind = relay.kind === "create" ? "create" : "get";
    // Код больше не нужен в адресе: история браузера его не сохранит.
    history.replaceState(null, "", location.pathname);
    if (!supported) {
      intro.textContent = texts.unsupported;
      return;
    }
    intro.textContent = introFor(kind, relay.options, "relay_");
    show(from, fill(texts.relay_from, {device: relay.device || "—", client: relay.client, address: relay.address}));
    warning.hidden = relay.sameAddress;
    hint.hidden = false;
    run({
      kind,
      options: relay.options,
      expires: relay.expires,
      finish: async (credential) => {
        say(texts.relay_sending);
        const body = completeRequest(relay.code, kind, fromB64(relay.options.challenge), credential);
        const reply = await fetch("/rpc/kitsulan.identity.v1.IdentityService/CompletePasskeyRelay", {
          method: "POST",
          headers: {"Content-Type": "application/proto"},
          body,
        });
        if (reply.ok) return showDone(texts.relay_done);
        // Ошибка Connect — JSON {code, message}: истёк или уже ответили — свой текст.
        const failure = await reply.json().catch(() => ({}));
        const relayText =
          failure.code === "not_found"
            ? texts.relay_gone
            : failure.code === "resource_exhausted"
              ? texts.relay_limited
              : fill(texts.failed, {error: failure.message || reply.status});
        throw Object.assign(new Error(relayText), {relayText});
      },
    });
    return;
  }

  // Локальный путь (Р331): запрос после `#`.
  const parse = (hash) => {
    try {
      const request = JSON.parse(new TextDecoder().decode(fromB64(hash)));
      const portOk = Number.isInteger(request.port) && request.port > 0 && request.port < 65536;
      const stateOk = typeof request.state === "string" && /^[A-Za-z0-9_-]{16,128}$/.test(request.state);
      const kindOk = request.kind === "get" || request.kind === "create";
      if (request.v !== 1 || !portOk || !stateOk || !kindOk || typeof request.options !== "object") return null;
      return request;
    } catch {
      return null;
    }
  };
  const request = parse(location.hash.slice(1));
  if (!request) return;
  // Запрос больше не нужен в адресе: история браузера его не сохранит.
  history.replaceState(null, "", location.pathname);
  if (!supported) {
    intro.textContent = texts.unsupported;
    return;
  }
  intro.textContent = introFor(request.kind, request.options, "");
  hint.hidden = false;
  run({
    kind: request.kind,
    options: request.options,
    expires: request.expires,
    finish: async (credential) => {
      say(texts.returning);
      const params = new URLSearchParams({
        state: request.state,
        r: toB64(encoder.encode(JSON.stringify(credentialJson(request.kind, credential)))),
      });
      location.replace(`http://127.0.0.1:${request.port}/passkey?${params}`);
    },
  });
})();
