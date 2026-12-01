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
