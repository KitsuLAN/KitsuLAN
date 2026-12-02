// SPDX-License-Identifier: AGPL-3.0-or-later
// Страница ключа доступа для приложения Tauri (мост WebAuthn, Р315, Р331). Приложение открывает её в
// системном браузере с запросом после `#`: base64url от JSON {v: 1, kind: "get" | "create", options,
// port, state, expires}; `options` — как у `@simplewebauthn/browser` (байты — base64url). Ответ ключа уходит
// только на http://127.0.0.1:<port> — приложению на этом же компьютере; оно отвечает переходом сюда же
// с `#done`.
(() => {
  const root = document.getElementById("passkey");
  if (!root) return;
  const texts = JSON.parse(root.dataset.texts || "{}");
  const intro = document.getElementById("intro");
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

  // Запрос приложения; что-то не так — null.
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

  // Ответ у приложения: оно вернуло браузер сюда с `#done` — новой загрузкой или сменой `#`.
  const showDone = () => {
    intro.textContent = texts.done;
    for (const element of [hint, status, button]) element.hidden = true;
  };
  window.addEventListener("hashchange", () => {
    if (location.hash === "#done") showDone();
  });

  const hash = location.hash.slice(1);
  if (hash === "done") {
    showDone();
    return;
  }
  if (root.dataset.available !== "true") {
    intro.textContent = texts.unavailable;
    return;
  }
  const request = parse(hash);
  if (!request) return;
  // Запрос больше не нужен в адресе: история браузера его не сохранит.
  history.replaceState(null, "", location.pathname);
  if (typeof window.PublicKeyCredential !== "function" || !navigator.credentials) {
    intro.textContent = texts.unsupported;
    return;
  }

  const options = request.options;
  if (request.kind === "create") {
    intro.textContent = texts.create.replace("{name}", options.user?.name ?? "");
  } else {
    intro.textContent = (options.allowCredentials || []).length > 0 ? texts.confirm : texts.login;
  }
  hint.hidden = false;
  button.hidden = false;

  const expired = () => typeof request.expires === "number" && Date.now() > request.expires;

  const ceremony = async () => {
    if (request.kind === "create") {
      const credential = await navigator.credentials.create({
        publicKey: {
          ...options,
          challenge: fromB64(options.challenge),
          user: {...options.user, id: fromB64(options.user.id)},
          excludeCredentials: credentialIds(options.excludeCredentials),
        },
      });
      const response = credential.response;
      return {
        id: credential.id,
        rawId: toB64(credential.rawId),
        type: credential.type,
        authenticatorAttachment: credential.authenticatorAttachment ?? undefined,
        clientExtensionResults: credential.getClientExtensionResults(),
        response: {
          clientDataJSON: toB64(response.clientDataJSON),
          attestationObject: toB64(response.attestationObject),
          transports: typeof response.getTransports === "function" ? response.getTransports() : [],
        },
      };
    }
    const credential = await navigator.credentials.get({
      publicKey: {
        ...options,
        challenge: fromB64(options.challenge),
        allowCredentials: credentialIds(options.allowCredentials),
      },
    });
    const response = credential.response;
    return {
      id: credential.id,
      rawId: toB64(credential.rawId),
      type: credential.type,
      authenticatorAttachment: credential.authenticatorAttachment ?? undefined,
      clientExtensionResults: credential.getClientExtensionResults(),
      response: {
        clientDataJSON: toB64(response.clientDataJSON),
        authenticatorData: toB64(response.authenticatorData),
        signature: toB64(response.signature),
        userHandle: response.userHandle ? toB64(response.userHandle) : undefined,
      },
    };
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
        return texts.failed.replace("{error}", error?.name || String(error));
    }
  };

  button.addEventListener("click", async () => {
    if (expired()) {
      button.hidden = true;
      say(texts.expired, true);
      return;
    }
    button.disabled = true;
    say(texts.waiting);
    try {
      const answer = await ceremony();
      if (expired()) {
        button.hidden = true;
        say(texts.expired, true);
        return;
      }
      button.hidden = true;
      say(texts.returning);
      const params = new URLSearchParams({
        state: request.state,
        r: toB64(new TextEncoder().encode(JSON.stringify(answer))),
      });
      location.replace(`http://127.0.0.1:${request.port}/passkey?${params}`);
    } catch (error) {
      say(errorText(error), true);
      button.textContent = texts.retry;
      button.disabled = false;
    }
  });
})();
