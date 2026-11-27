defmodule KitsulanWeb.StaticFiles do
  @moduledoc """
  Статика инстанса, которую клиент берёт по адресу статики
  (`GetInstanceInfo.static_url`): пока CDN нет, её раздаёт само ядро.

  Сейчас здесь только картинки эмодзи — Twemoji, CC-BY 4.0, см.
  `priv/static/emoji/NOTICE.md`. Клиент просит `/emoji/<коды>.svg?v=N`;
  версия набора — в адресе, поэтому кеш на год. SVG не исполняет скриптов.
  В образе рядом с SVG лежат сжатые копии `.gz` (Dockerfile).

  Когда статику возьмёт CDN, администратор задаёт `KITSULAN_STATIC_URL`, а
  этот модуль уходит из `KitsulanWeb.Endpoint` целиком.
  """
  use Plug.Builder

  plug Plug.Static,
    at: "/emoji",
    from: {:kitsulan, "priv/static/emoji"},
    gzip: true,
    cache_control_for_etags: "public, max-age=31536000, immutable",
    headers: %{
      "x-content-type-options" => "nosniff",
      "content-security-policy" => "default-src 'none'; style-src 'unsafe-inline'; sandbox"
    }
end
