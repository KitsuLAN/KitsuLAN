// SPDX-License-Identifier: AGPL-3.0-or-later
// Панель администратора (Р298): подключение LiveView, меню на телефоне, подтверждение опасных кнопок.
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

  // Меню на телефоне.
  const toggle = (open) => {
    for (const element of document.querySelectorAll("[data-sidebar], [data-sidebar-overlay]")) {
      element.toggleAttribute("data-open", open);
    }
  };
  document.addEventListener("click", (event) => {
    if (event.target.closest("[data-sidebar-toggle]")) toggle(true);
    else if (event.target.closest("[data-sidebar-close], [data-sidebar-overlay]")) toggle(false);
  });
})();
