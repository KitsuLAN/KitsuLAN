# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.LinkHTML do
  @moduledoc """
  Страница-предупреждение короткой ссылки на чужой сайт (Р340): кто и когда её создал, имя сайта
  (ASCII, IDN — punycode: похожие буквы не спрячут чужое имя) и полный адрес; «Перейти» — обычная
  ссылка без `Referer` и `opener`, «Не переходить» — на главную. Без скриптов и автоперехода; вид —
  общий `page.css` страниц ядра.
  """

  use Phoenix.Component

  @texts %{
    ru: %{
      title: "Ссылка ведёт на другой сайт",
      made_by: "Короткая ссылка от {author}, {date}. Она ведёт не на этот сервер, а на сайт",
      member: "участника сервера",
      check:
        "Проверьте адрес: сервер не знает, что на этом сайте. Не вводите там пароль от «{instance}».",
      go: "Перейти на {site}",
      stay: "Не переходить"
    },
    en: %{
      title: "This link leads to another site",
      made_by: "A short link from {author}, {date}. It leads away from this server, to",
      member: "a member of this server",
      check:
        "Check the address: the server doesn't know what is on that site. Don't enter your {instance} password there.",
      go: "Go to {site}",
      stay: "Don't go"
    }
  }

  def show(assigns) do
    t = Map.fetch!(@texts, assigns.lang)
    {scheme, site, path} = split_site(assigns.url)

    author =
      case assigns.author do
        %{display_name: name} when name not in [nil, ""] -> name
        %{username: username} -> "@" <> username
        nil -> t.member
      end

    assigns =
      Map.merge(assigns, %{
        site: site,
        scheme: scheme,
        path: path,
        title: t.title,
        made_by:
          t.made_by
          |> String.replace("{author}", author)
          |> String.replace("{date}", date(assigns.created_at, assigns.lang)),
        check: String.replace(t.check, "{instance}", assigns.instance),
        go: String.replace(t.go, "{site}", site),
        stay: t.stay
      })

    ~H"""
    <!DOCTYPE html>
    <html lang={Atom.to_string(@lang)}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="no-referrer" />
        <meta name="robots" content="noindex, nofollow" />
        <title>{@title} · {@instance}</title>
        <link rel="stylesheet" href="/passkey/page.css" />
      </head>
      <body>
        <main class="card">
          <p class="brand">KitsuLAN</p>
          <p class="instance">{@instance}</p>
          <h1>{@title}</h1>
          <p>{@made_by}:</p>
          <p class="target"><code>{@scheme}<strong>{@site}</strong>{@path}</code></p>
          <p class="hint">{@check}</p>
          <a class="button" href={@url} rel="noopener noreferrer nofollow">{@go}</a>
          <a class="button secondary" href="/">{@stay}</a>
        </main>
      </body>
    </html>
    """
  end

  # Адрес — на три части: до имени сайта (схема), имя сайта (с портом и `[]` у IPv6) и остальное.
  # Имя и пароль в адресе ядро не принимает (`Kitsulan.ShortLinks.check_target/1`): после `://` сразу
  # идёт имя.
  defp split_site(url) do
    [scheme, rest] = String.split(url, "://", parts: 2)
    {site, tail} = split_authority(rest)
    {scheme <> "://", site, tail}
  end

  defp split_authority(rest) do
    case :binary.match(rest, ["/", "?", "#"]) do
      {at, _} -> {binary_part(rest, 0, at), binary_part(rest, at, byte_size(rest) - at)}
      :nomatch -> {rest, ""}
    end
  end

  defp date(%DateTime{} = at, :ru), do: Calendar.strftime(at, "%d.%m.%Y")
  defp date(%DateTime{} = at, :en), do: Calendar.strftime(at, "%B %-d, %Y")
end
