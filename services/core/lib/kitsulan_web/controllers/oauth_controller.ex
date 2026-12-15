defmodule KitsulanWeb.OAuthController do
  use KitsulanWeb, :controller
  alias Kitsulan.Identity.{Connections, OAuth, Sso, User}
  alias Kitsulan.Repo
  @cookie "__Host-kitsulan-link"
  @opts [secure: true, http_only: true, same_site: "Lax", path: "/", max_age: 600, encrypt: true]

  def start(conn, %{"ticket" => ticket}) when is_binary(ticket) do
    case OAuth.authorize(ticket) do
      {:ok, url, flow} ->
        conn |> put_resp_cookie(@cookie, {:start, flow}, @opts) |> redirect(external: url)

      _ ->
        failed(conn)
    end
  end

  def start(conn, _), do: failed(conn)

  def callback(conn, params) do
    with {:start, flow} <- cookie(conn),
         {:ok, account} <- OAuth.exchange(flow, conn.path_params["provider"], params) do
      complete(conn, flow, account)
    else
      _ -> failed(conn)
    end
  end

  defp complete(conn, %{login: true} = flow, account) do
    case Sso.issue(flow, account) do
      {:ok, code} ->
        conn
        |> clear()
        |> html("""
        <!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Вход в KitsuLAN</title>
        <h1>Вход в KitsuLAN</h1>
        <p>Внешний аккаунт — <strong>#{escape(account.name)}</strong></p>
        <p>Введите код только в том окне KitsuLAN, где начали вход. Никому его не сообщайте.</p>
        <h2><code>#{code}</code></h2>
        <p>Код действует 5 минут с начала входа. Если вы не запрашивали вход, закройте страницу.</p></html>
        """)

      _ ->
        conn
        |> clear()
        |> put_status(400)
        |> text(
          "Вход не подтверждён. Проверьте разрешение в настройках безопасности KitsuLAN и начните заново."
        )
    end
  end

  defp complete(conn, flow, account) do
    with %User{username: username} <- Repo.get(User, flow.uid),
         %{name: service} <- OAuth.find(account.provider) do
      csrf = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

      conn
      |> put_resp_cookie(@cookie, {:confirm, flow.uid, flow.key, account, csrf}, @opts)
      |> html("""
      <!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Подключение к KitsuLAN</title>
      <h1>Подтвердите привязку</h1>
      <p>Профиль KitsuLAN — <strong>#{escape(username)}</strong></p>
      <p>#{escape(service)} — <strong>#{escape(account.name)}</strong></p>
      <p>Привязку увидите только вы. Если это не ваши аккаунты, закройте страницу.</p>
      <form method="post" action="/connections/oauth/confirm">
      <input type="hidden" name="csrf" value="#{csrf}">
      <button>Связать аккаунты</button></form></html>
      """)
    else
      _ -> failed(conn)
    end
  end

  def confirm(conn, _) do
    with {:confirm, uid, key, account, csrf} <- cookie(conn),
         %{"csrf" => ^csrf} <- conn.body_params,
         %{id: _} = provider <- OAuth.find(account.provider),
         true <- account[:provider_key] == OAuth.provider_key(provider),
         {:ok, :ok} <- Connections.finish_oauth(uid, key, account) do
      conn |> clear() |> text("Аккаунты связаны. Можно вернуться в KitsuLAN.")
    else
      _ -> failed(conn)
    end
  end

  defp cookie(conn), do: fetch_cookies(conn, encrypted: [@cookie]).cookies[@cookie]
  defp clear(conn), do: delete_resp_cookie(conn, @cookie, secure: true, path: "/")

  defp failed(conn),
    do:
      conn
      |> clear()
      |> put_status(400)
      |> text("Не удалось подтвердить аккаунт. Начните заново в KitsuLAN.")

  defp escape(s), do: s |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
