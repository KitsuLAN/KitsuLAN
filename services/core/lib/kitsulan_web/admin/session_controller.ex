defmodule KitsulanWeb.Admin.SessionController do
  @moduledoc """
  Вход в панель администратора и выход (Р298, `KitsulanWeb.Admin.Auth`): имя и пароль, затем, если
  включён, второй фактор. Попытки считает тот же предел, что у входа в клиенте (Р151).
  Не администратору сессия не остаётся: устройство тут же отзывается.
  """

  use KitsulanWeb, :controller

  alias Kitsulan.{Error, Identity}
  alias Kitsulan.Identity.Email
  alias KitsulanWeb.Admin.Auth
  alias KitsulanWeb.Rpc.Limits

  plug :put_view, html: KitsulanWeb.Admin.SessionHTML
  plug :put_layout, false

  def new(conn, _params) do
    case Auth.current(get_session(conn, Auth.session_key())) do
      {:ok, _user, _device} -> redirect(conn, to: ~p"/admin")
      :error -> render(conn, :login, error: nil, username: "")
    end
  end

  def create(conn, %{"username" => username, "password" => password} = params)
      when is_binary(username) and is_binary(password) do
    device = %{
      name: Auth.device_name(),
      client_kind: :web,
      client_version: "",
      remote_ip: remote_ip(conn)
    }

    with :ok <- Limits.check(:login, remote_ip(conn), Email.subject(username)),
         {:ok, result} <-
           Identity.login(username, password, device, Map.get(params, "email_code", "")) do
      case result do
        %{email_code_required: true} ->
          render(conn, :login, error: nil, username: username, email_step: true)

        %{second_factor: challenge} ->
          render_factor(conn, challenge.ticket, nil)

        %{user: user, session: session} ->
          finish(conn, user, session)
      end
    else
      {:error, %Error{} = error} ->
        conn
        |> put_status(401)
        |> render(:login,
          error: error.message,
          username: username,
          email_step: Map.has_key?(params, "email_code")
        )
    end
  end

  def code(conn, %{"ticket" => ticket, "code" => code} = params)
      when is_binary(ticket) and is_binary(code) do
    with :ok <- Limits.check(:second_factor, remote_ip(conn)),
         {:ok, assertion} <- decode_assertion(params["passkey"]),
         {:ok, %{user: user, session: session}} <-
           Identity.login_second_factor(ticket, code, remote_ip(conn), assertion) do
      finish(conn, user, session)
    else
      {:error, %Error{} = error} ->
        conn |> put_status(401) |> render_factor(ticket, error.message)
    end
  end

  def code(conn, _), do: send_resp(conn, 400, "")

  defp render_factor(conn, ticket, error) do
    options =
      with :ok <- Limits.check(:passkey_login, remote_ip(conn)),
           {:ok, opts} <- Identity.factor_options(ticket) do
        encode = &Base.url_encode64(&1, padding: false)

        %{
          challenge: encode.(opts.challenge),
          allow: Enum.map(opts.allow, encode),
          rpId: opts.rp_id,
          timeout: opts.timeout_ms
        }
        |> Jason.encode!()
        |> encode.()
      else
        _ -> nil
      end

    render(conn, :code, error: error, ticket: ticket, options: options)
  end

  defp decode_assertion(nil), do: {:ok, nil}

  defp decode_assertion(fields) when is_map(fields) do
    Enum.reduce_while(
      ~w(challenge credential_id client_data_json authenticator_data signature user_handle)a,
      {:ok, %{}},
      fn field, {:ok, acc} ->
        with value when is_binary(value) <- fields[Atom.to_string(field)],
             {:ok, bytes} <- Base.url_decode64(value, padding: false) do
          {:cont, {:ok, Map.put(acc, field, bytes)}}
        else
          _ -> {:halt, {:error, Identity.SecondFactor.stale_ticket()}}
        end
      end
    )
  end

  defp decode_assertion(_), do: {:error, Identity.SecondFactor.stale_ticket()}

  def delete(conn, _params) do
    case Auth.current(get_session(conn, Auth.session_key())) do
      {:ok, _user, device} -> Identity.logout(device)
      :error -> :ok
    end

    conn |> configure_session(drop: true) |> redirect(to: ~p"/admin/login")
  end

  # Сессия — только администратору; иначе её устройство тут же отзывается.
  defp finish(conn, user, %{reactivation_ticket: _, device: device}) do
    Identity.logout(device)

    conn
    |> put_status(403)
    |> render(:login,
      error: "Сначала включите аккаунт в клиенте KitsuLAN",
      username: user.username
    )
  end

  defp finish(conn, user, session) do
    case KitsulanWeb.Connect.authorize(:admin, user) do
      :ok ->
        conn
        |> configure_session(renew: true)
        |> put_session(Auth.session_key(), session.token)
        |> redirect(to: ~p"/admin")

      {:error, %Error{} = error} ->
        Identity.logout(session.device)
        conn |> put_status(403) |> render(:login, error: error.message, username: user.username)
    end
  end

  defp remote_ip(conn), do: conn.remote_ip |> :inet.ntoa() |> to_string()
end
