# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.LinkController do
  @moduledoc """
  Короткие ссылки (Р337, Р340).

  `GET /d/<код>` — код входа с другого устройства или ответа ключа через ядро: QR и поле со ссылкой в
  приложении. Ядро ищет код по хешу (в базе по-прежнему только хеши) и переадресует на страницу, где
  его вводят: `/login?handoff=1&code=…` веб-клиента или `/passkey?relay=…` ядра. Код не найден, срок
  вышел или он уже решён — страница «Страницы нет». Сессия не нужна: у нового устройства её ещё нет.

  `GET /s/<код>` — общая короткая ссылка (`Kitsulan.ShortLinks`). Свой адрес инстанса — сразу
  переадресация на путь (это не открытая переадресация: путь свой). Чужой сайт — всегда страница-
  предупреждение (`KitsulanWeb.LinkHTML`): кто и когда создал, имя сайта и полный адрес, «Перейти» и
  «Не переходить», без автоперехода. Нет ссылки, удалена или срок вышел — «Страницы нет».

  Открытие — не больше 60 в минуту на адрес (`link_open`), против перебора.
  """

  use KitsulanWeb, :controller

  alias Kitsulan.{Error, Instance, ShortLinks}
  alias Kitsulan.Identity.{Handoff, PasskeyRelays, ShortCode}
  alias KitsulanWeb.PageLang
  alias KitsulanWeb.Rpc.Limits

  def code(conn, %{"code" => code}) do
    with :ok <- limit(conn),
         {:ok, code} <- ShortCode.canonical(code) do
      cond do
        Handoff.waiting?(code) ->
          go(conn, "/login?" <> URI.encode_query(handoff: 1, code: code, api: origin(conn)))

        PasskeyRelays.waiting?(code) ->
          go(conn, "/passkey?" <> URI.encode_query(relay: code))

        true ->
          error_page(conn, 404)
      end
    else
      {:error, :limited, retry_after_ms} ->
        limited(conn, retry_after_ms)

      :error ->
        error_page(conn, 404)
    end
  end

  def short(conn, %{"code" => code}) do
    with :ok <- limit(conn),
         {:ok, link, author} <- ShortLinks.resolve_with_author(code) do
      if link.external do
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_view(html: KitsulanWeb.LinkHTML)
        |> render(:show,
          lang: PageLang.from_conn(conn),
          instance: Instance.settings().name,
          url: link.target,
          author: author,
          created_at: link.inserted_at
        )
      else
        go(conn, link.target)
      end
    else
      {:error, :limited, retry_after_ms} -> limited(conn, retry_after_ms)
      {:error, %Error{}} -> error_page(conn, 404)
    end
  end

  defp limited(conn, retry_after_ms) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(div(retry_after_ms + 999, 1000)))
    |> error_page(429)
  end

  defp limit(conn) do
    case Limits.check(:link_open, conn.remote_ip |> :inet.ntoa() |> to_string()) do
      :ok -> :ok
      {:error, %Error{retry_after_ms: ms}} -> {:error, :limited, ms || 60_000}
    end
  end

  # Переадресация внутри своего адреса: путь — свой, проверен при создании (`ShortLinks.check_target/1`).
  defp go(conn, path) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> redirect(to: path)
  end

  # Адрес сервера, каким его видит браузер: странице входа он нужен, чтобы не подтвердить вход аккаунтом
  # другого сервера (`api` у Fluxer). За шлюзом — схема из `X-Forwarded-Proto` и имя без порта (шлюз
  # слушает 443, `Host` — его `$host`); напрямую — схема и порт запроса.
  defp origin(conn) do
    host = if String.contains?(conn.host, ":"), do: "[#{conn.host}]", else: conn.host

    case get_req_header(conn, "x-forwarded-proto") do
      [proto | _] when proto in ["http", "https"] ->
        "#{proto}://#{host}"

      _ ->
        default = if conn.scheme == :https, do: 443, else: 80
        port = if conn.port == default, do: "", else: ":#{conn.port}"
        "#{conn.scheme}://#{host}#{port}"
    end
  end

  defp error_page(conn, status) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> put_view(html: KitsulanWeb.ErrorHTML)
    |> render("#{status}.html", status: status)
  end
end
