defmodule KitsulanWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :kitsulan

  # Ядро — API без cookie и форм: сессия — токен в Authorization, тела
  # команд читает KitsulanWeb.Connect сам, поэтому ни Plug.Session, ни
  # Plug.Parsers, ни MethodOverride здесь нет.

  plug Plug.Static,
    at: "/",
    from: :kitsulan,
    gzip: not code_reloading?,
    only: KitsulanWeb.static_paths(),
    raise_on_missing_only: code_reloading?

  # Статика инстанса (картинки эмодзи), пока её не раздаёт CDN.
  plug KitsulanWeb.StaticFiles

  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :kitsulan
  end

  # Настоящий адрес клиента за краем (Ш7б) — до всего, что смотрит на адрес.
  plug KitsulanWeb.ClientAddress
  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Head
  # Запросы с другого адреса — веб-клиент и Tauri (Р60).
  plug KitsulanWeb.Cors
  plug KitsulanWeb.Router
end
