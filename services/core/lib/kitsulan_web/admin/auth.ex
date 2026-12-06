defmodule KitsulanWeb.Admin.Auth do
  @moduledoc """
  Вход в панель администратора (Р298). Панель входит, как клиент: имя, пароль и код из приложения
  через `Kitsulan.Identity`; вход создаёт устройство «Панель администратора» — на него действуют срок
  жизни устройств и «закрыть сессии», а сам вход виден среди устройств человека. Токен этой сессии
  лежит в cookie панели (подписанной и зашифрованной, `KitsulanWeb.Admin.Cookie`).

  Страницы держат число нерешённых жалоб для меню (Р365): тема `Kitsulan.Reports.Review.topic/0`.

  Каждая страница и каждое подключение LiveView проверяют токен заново: устройство не отозвано,
  человек — администратор, и код из приложения включён, если сервер его требует
  (`KitsulanWeb.Connect.authorize/2`). Устройство отозвали — открытые страницы уходят на вход.
  """

  use KitsulanWeb, :verified_routes

  import Plug.Conn, only: [get_session: 2, halt: 1]

  alias Kitsulan.Identity

  @session_key "admin_token"

  @doc "Имя устройства панели среди устройств человека."
  def device_name, do: "Панель администратора"

  @doc "Ключ токена в сессии панели."
  def session_key, do: @session_key

  @doc "Действующий администратор по токену сессии панели: `{:ok, человек, устройство}` или `:error`."
  @spec current(String.t() | nil) ::
          {:ok, Kitsulan.Identity.User.t(), Kitsulan.Identity.Device.t()} | :error
  def current(nil), do: :error

  def current(token) do
    with {:ok, %{user: user, device: device}} <- Identity.authenticate(token),
         :ok <- KitsulanWeb.Connect.authorize(:admin, user) do
      {:ok, user, device}
    else
      _ -> :error
    end
  end

  # --- LiveView ---

  def on_mount(:default, _params, session, socket) do
    case current(session[@session_key]) do
      {:ok, user, device} ->
        if Phoenix.LiveView.connected?(socket) do
          Phoenix.PubSub.subscribe(Kitsulan.PubSub, "device:#{device.id}")
          Phoenix.PubSub.subscribe(Kitsulan.PubSub, Kitsulan.Reports.Review.topic())
        end

        socket =
          socket
          |> Phoenix.Component.assign(:admin, user)
          |> Phoenix.Component.assign(:device, device)
          |> Phoenix.Component.assign(:pending_reports, Kitsulan.Reports.Review.pending_count())
          |> Phoenix.LiveView.attach_hook(:revoked, :handle_info, &revoked/2)
          |> Phoenix.LiveView.attach_hook(:reports, :handle_info, &reports/2)

        {:cont, socket}

      :error ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/admin/login")}
    end
  end

  # Устройство панели отозвали (выход, «закрыть сессии», отключение человека) — на вход.
  defp revoked(:device_revoked, socket),
    do: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/admin/login")}

  defp revoked(_message, socket), do: {:cont, socket}

  # Очередь жалоб изменилась (Р365) — число у пункта меню.
  defp reports(:reports_changed, socket) do
    count = Kitsulan.Reports.Review.pending_count()
    {:halt, Phoenix.Component.assign(socket, :pending_reports, count)}
  end

  defp reports(_message, socket), do: {:cont, socket}

  # --- Plug для обычных страниц ---

  @doc "Пропускает только вошедшего администратора, иначе — на вход."
  def require_admin(conn, _opts) do
    case current(get_session(conn, @session_key)) do
      {:ok, user, device} ->
        conn |> Plug.Conn.assign(:admin, user) |> Plug.Conn.assign(:device, device)

      :error ->
        conn |> Phoenix.Controller.redirect(to: ~p"/admin/login") |> halt()
    end
  end
end
