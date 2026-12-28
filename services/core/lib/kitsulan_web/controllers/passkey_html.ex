# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.PasskeyHTML do
  @moduledoc """
  Страница ключа доступа для приложения Tauri (`KitsulanWeb.PasskeyController`, Р331, Р334): документ
  целиком, без вёрстки панели. Тексты — на русском и английском; те, что нужны скрипту, лежат в
  `data-texts`; просьба ответа через ядро — в `data-relay` (или `data-relay-error`).
  """

  use Phoenix.Component

  @texts %{
    ru: %{
      title: "Ключ доступа",
      open_from_app:
        "Эту страницу открывает приложение KitsuLAN, когда спрашивает ключ доступа. Вернитесь в приложение и начните снова.",
      unavailable:
        "На этом сервере нет ключей доступа: они работают, когда у сервера есть имя в DNS.",
      login: "Приложение KitsuLAN на этом компьютере просит войти ключом доступа.",
      confirm:
        "Приложение KitsuLAN на этом компьютере просит подтвердить действие ключом доступа.",
      create: "Приложение KitsuLAN на этом компьютере просит создать ключ доступа для {name}.",
      not_you: "Если вы ничего не начинали в приложении, закройте эту страницу.",
      continue: "Продолжить",
      retry: "Попробовать снова",
      waiting: "Ждём ключ…",
      returning: "Готово — передаём ответ приложению…",
      done: "Готово. Вернитесь в приложение KitsuLAN — эту вкладку можно закрыть.",
      expired: "Время вышло. Вернитесь в приложение и начните снова.",
      cancelled: "Ключ не выбран, или время вышло.",
      exists: "На этом устройстве уже есть ключ для этой учётной записи.",
      wrong_site: "Адрес страницы не совпадает с именем сервера. Откройте сервер по его имени.",
      unsupported: "Этот браузер не умеет ключи доступа.",
      failed: "Не получилось: {error}",
      relay_login: "Приложение KitsuLAN просит войти ключом доступа.",
      relay_confirm: "Приложение KitsuLAN просит подтвердить действие ключом доступа.",
      relay_create: "Приложение KitsuLAN просит создать ключ доступа для {name}.",
      relay_from: "Просит: «{device}», {client}, адрес {address}.",
      relay_other_address:
        "Запрос пришёл с другого адреса, чем эта страница. Продолжайте, только если ключ просит ваше приложение — например, на компьютере рядом.",
      relay_sending: "Передаём ответ приложению…",
      relay_done: "Готово. Приложение получит ответ само — эту страницу можно закрыть.",
      relay_gone: "Код не найден или срок вышел — попросите в приложении новый.",
      relay_limited: "Слишком много попыток — подождите немного и откройте ссылку снова."
    },
    en: %{
      title: "Passkey",
      open_from_app:
        "The KitsuLAN app opens this page when it asks for a passkey. Go back to the app and start again.",
      unavailable: "This server has no passkeys: they work when the server has a DNS name.",
      login: "The KitsuLAN app on this computer asks you to sign in with a passkey.",
      confirm: "The KitsuLAN app on this computer asks you to confirm an action with a passkey.",
      create: "The KitsuLAN app on this computer asks you to create a passkey for {name}.",
      not_you: "If you didn't start anything in the app, close this page.",
      continue: "Continue",
      retry: "Try again",
      waiting: "Waiting for the passkey…",
      returning: "Done — handing the answer to the app…",
      done: "Done. Go back to the KitsuLAN app — you can close this tab.",
      expired: "Time is up. Go back to the app and start again.",
      cancelled: "No passkey was chosen, or the time ran out.",
      exists: "This device already has a passkey for this account.",
      wrong_site: "The page address doesn't match the server name. Open the server by its name.",
      unsupported: "This browser doesn't support passkeys.",
      failed: "Something went wrong: {error}",
      relay_login: "The KitsuLAN app asks you to sign in with a passkey.",
      relay_confirm: "The KitsuLAN app asks you to confirm an action with a passkey.",
      relay_create: "The KitsuLAN app asks you to create a passkey for {name}.",
      relay_from: "Requested by “{device}”, {client}, address {address}.",
      relay_other_address:
        "This request came from a different address than this page. Continue only if your own app is asking — for example, on a computer next to you.",
      relay_sending: "Handing the answer to the app…",
      relay_done: "Done. The app will get the answer on its own — you can close this page.",
      relay_gone: "The code was not found or has expired — ask the app for a new one.",
      relay_limited: "Too many attempts — wait a little and open the link again."
    }
  }

  @doc "Тексты страницы на языке `lang` (`:ru` или `:en`)."
  @spec texts(:ru | :en) :: %{atom() => String.t()}
  def texts(lang), do: Map.fetch!(@texts, lang)

  # Шаблон контроллера: `lang`, `t` (`texts/1`), `instance` — имя сервера, `available` — есть ли ключи,
  # `relay` — просьба ответа через ядро (карта для скрипта), `:gone`, `:limited` или `nil`.
  def show(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={@lang}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="no-referrer" />
        <meta name="robots" content="noindex" />
        <title>{@t.title} · {@instance}</title>
        <link rel="stylesheet" href="/passkey/page.css" />
        <link rel="stylesheet" href="/passkey/passkey.css" />
        <script defer src="/passkey/passkey.js">
        </script>
      </head>
      <body>
        <main
          id="passkey"
          class="card"
          data-available={to_string(@available)}
          data-texts={Jason.encode!(@t)}
          data-relay={if is_map(@relay), do: Jason.encode!(@relay)}
          data-relay-error={if is_atom(@relay) and @relay != nil, do: @relay}
        >
          <p class="brand">KitsuLAN</p>
          <p class="instance">{@instance}</p>
          <h1>{@t.title}</h1>
          <p id="intro">{@t.open_from_app}</p>
          <p id="from" class="hint" hidden></p>
          <p id="warning" class="warning" hidden>{@t.relay_other_address}</p>
          <p id="hint" class="hint" hidden>{@t.not_you}</p>
          <p id="status" class="status" role="status" hidden></p>
          <button id="continue" type="button" hidden>{@t.continue}</button>
        </main>
      </body>
    </html>
    """
  end
end
