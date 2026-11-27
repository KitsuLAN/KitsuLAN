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

  # Картинки эмодзи (Twemoji, CC-BY 4.0, см. priv/static/emoji/NOTICE.md):
  # клиент берёт `/emoji/<коды>.svg?v=N` с адреса статики — это ядро. Версия
  # набора — в адресе, поэтому кеш на год; SVG не исполняет скриптов.
  plug Plug.Static,
    at: "/emoji",
    from: {:kitsulan, "priv/static/emoji"},
    gzip: not code_reloading?,
    cache_control_for_etags: "public, max-age=31536000, immutable",
    headers: %{
      "x-content-type-options" => "nosniff",
      "content-security-policy" => "default-src 'none'; style-src 'unsafe-inline'; sandbox"
    }

  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :kitsulan
  end

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Head
  # Запросы с другого адреса — веб-клиент и Tauri (Р60).
  plug KitsulanWeb.Cors
  plug KitsulanWeb.Router
end
