defmodule KitsulanWeb.PasskeyController do
  @moduledoc """
  `GET /passkey` — страница ключа доступа для приложения Tauri (мост WebAuthn, Р315, Р331).

  В окне приложения ключа нет: его страница — `tauri://localhost`, а ключ привязан к имени сервера.
  Приложение открывает эту страницу в системном браузере; вызов ядра, порт и метка — после `#`, на
  сервер они не уходят. Скрипт страницы (`priv/static/passkey/passkey.js`) спрашивает ключ и отдаёт
  ответ только на `http://127.0.0.1:<порт>` — приложению на этом же компьютере. Ядро здесь лишь
  раздаёт страницу: ответ ключа проверит обычная команда, с которой придёт приложение.
  """

  use KitsulanWeb, :controller

  alias Kitsulan.Identity.Passkeys
  alias Kitsulan.Instance

  plug :put_view, html: KitsulanWeb.PasskeyHTML
  plug :put_layout, false

  def show(conn, _params) do
    lang = lang(conn)

    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:show,
      lang: lang,
      t: KitsulanWeb.PasskeyHTML.texts(lang),
      instance: Instance.settings().name,
      available: Passkeys.available?()
    )
  end

  # Язык страницы — первый из русского и английского в `Accept-Language`; иначе английский.
  defp lang(conn) do
    conn
    |> get_req_header("accept-language")
    |> List.first("")
    |> String.split(",")
    |> Enum.find_value(:en, fn tag ->
      case tag |> String.split(";") |> hd() |> String.trim() |> String.downcase() do
        "ru" <> _ -> :ru
        "en" <> _ -> :en
        _ -> nil
      end
    end)
  end
end
