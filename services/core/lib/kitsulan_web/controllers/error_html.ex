# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.ErrorHTML do
  @moduledoc """
  Страница ошибки для браузера — вместо JSON `KitsulanWeb.ErrorJSON`, когда браузер просит `text/html`
  (`render_errors` в `config/config.exs`): неизвестный адрес, сбой и прочее. Вид — как у страницы ключа
  доступа (`/passkey/page.css`), имя сервера сверху; язык — `KitsulanWeb.PageLang`. При сбое — id
  запроса для администратора, как в клиенте.

  За шлюзом сюда приходят только пути ядра (`/admin/…`, `/passkey/…`, `/rpc/…`): прочие отдаёт
  веб-клиент. Без шлюза (ядро одно) — любой неизвестный адрес, в том числе страницы веб-клиента.
  """

  use Phoenix.Component

  @texts %{
    ru: %{
      not_found: "Страницы нет",
      not_found_text:
        "Такой страницы на этом сервере нет. Возможно, ссылка устарела или в ней опечатка.",
      failed: "Что-то пошло не так",
      failed_text:
        "Сервер не смог ответить на запрос. Если это повторяется, сообщите администратору id запроса:",
      other: "Не получилось открыть страницу",
      other_text: "Сервер ответил: {status}.",
      home: "На главную"
    },
    en: %{
      not_found: "Page not found",
      not_found_text:
        "There is no such page on this server. The link may be outdated or mistyped.",
      failed: "Something went wrong",
      failed_text:
        "The server couldn't handle the request. If it keeps happening, give the administrator the request ID:",
      other: "Couldn't open the page",
      other_text: "The server answered: {status}.",
      home: "Go to the home page"
    }
  }

  # `render_errors` зовёт с шаблоном `"<код>.html"`; `conn` в `assigns` кладёт `Phoenix.Controller`.
  def render(_template, %{status: status} = assigns) do
    conn = assigns[:conn]
    lang = if conn, do: KitsulanWeb.PageLang.from_conn(conn), else: :en
    t = Map.fetch!(@texts, lang)

    {title, text} =
      cond do
        status == 404 -> {t.not_found, t.not_found_text}
        status >= 500 -> {t.failed, t.failed_text}
        true -> {t.other, String.replace(t.other_text, "{status}", status_line(status))}
      end

    page(%{
      lang: Atom.to_string(lang),
      instance: instance_name(),
      title: title,
      text: text,
      request_id: if(status >= 500, do: request_id(conn)),
      home: t.home
    })
  end

  defp page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={@lang}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="no-referrer" />
        <meta name="robots" content="noindex" />
        <title>{@title} · {@instance}</title>
        <link rel="stylesheet" href="/passkey/page.css" />
      </head>
      <body>
        <main class="card">
          <p class="brand">KitsuLAN</p>
          <p class="instance">{@instance}</p>
          <h1>{@title}</h1>
          <p>{@text}</p>
          <p :if={@request_id}><code>{@request_id}</code></p>
          <a class="button" href="/">{@home}</a>
        </main>
      </body>
    </html>
    """
  end

  defp status_line(status) do
    "#{status} #{Plug.Conn.Status.reason_phrase(status)}"
  rescue
    ArgumentError -> Integer.to_string(status)
  end

  # Сбой мог прийти и от базы: имя сервера — если читается, иначе просто KitsuLAN.
  defp instance_name do
    Kitsulan.Instance.settings().name
  rescue
    _ -> "KitsuLAN"
  catch
    :exit, _ -> "KitsuLAN"
  end

  defp request_id(nil), do: Logger.metadata()[:request_id]

  defp request_id(conn) do
    case Plug.Conn.get_resp_header(conn, "x-request-id") do
      [id | _] -> id
      [] -> Logger.metadata()[:request_id]
    end
  end
end
