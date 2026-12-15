// SPDX-License-Identifier: AGPL-3.0-or-later
// Панель администратора (Р298): подключение LiveView и подтверждение опасных кнопок. Меню на
// телефоне — командами LiveView (`KitsulanWeb.Admin.Layouts`).
(() => {
  const csrf = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");
  const liveSocket = new window.LiveView.LiveSocket("/admin/live", window.Phoenix.Socket, {
    params: {_csrf_token: csrf},
  });
  liveSocket.connect();
  window.liveSocket = liveSocket;

  // Кнопка с data-confirm: без согласия событие дальше не идёт (до обработчика LiveView).
  window.addEventListener(
    "click",
    (event) => {
      const target = event.target.closest("[data-confirm]");
      if (target && !window.confirm(target.getAttribute("data-confirm"))) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    },
    true,
  );
})();

// Второй шаг входа в панель (Р407).
document.querySelector("form[data-passkey]")?.addEventListener("submit", async (event) => {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector("button");
  const error = form.querySelector("[role=alert]");
  const decode = (s) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0));
  const encode = (buffer) => btoa(String.fromCharCode(...new Uint8Array(buffer)))
    .replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
  button.disabled = true;
  error.hidden = true;
  try {
    const opts = JSON.parse(new TextDecoder().decode(decode(form.dataset.passkey)));
    const credential = await navigator.credentials.get({publicKey: {
      challenge: decode(opts.challenge), rpId: opts.rpId, timeout: opts.timeout,
      userVerification: "required",
      allowCredentials: opts.allow.map(id => ({type: "public-key", id: decode(id)})),
    }});
    const response = credential.response;
    const fields = {
      challenge: opts.challenge,
      credential_id: encode(credential.rawId),
      client_data_json: encode(response.clientDataJSON),
      authenticator_data: encode(response.authenticatorData),
      signature: encode(response.signature),
      user_handle: encode(response.userHandle),
    };
    for (const [name, value] of Object.entries(fields)) {
      form.append(Object.assign(document.createElement("input"), {type: "hidden", name: `passkey[${name}]`, value}));
    }
    form.submit();
  } catch {
    error.hidden = false;
    button.disabled = false;
  }
});
