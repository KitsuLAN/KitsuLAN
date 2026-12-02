defmodule KitsulanWeb.Rpc.LoginHandoffFlowTest do
  @moduledoc "Ш5.5, Р29: вход с другого устройства — просьба, сведения, подтверждение, опрос, отказы."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Audit, Repo}
  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Identity.{Device, Handoff, LoginHandoff, Totp}
  alias Kitsulan.Identity.V1, as: Id

  @identity "kitsulan.identity.v1.IdentityService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :reset_limits]

  defp reset_limits(_ctx) do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
  end

  defp start(conn) do
    {:ok, started} =
      call(conn, @identity, "StartLoginHandoff", %Id.StartLoginHandoffRequest{
        device_name: "Ноутбук в библиотеке",
        client: %Common.ClientInfo{kind: :CLIENT_KIND_WEB, version: "0.9.1"}
      })

    started
  end

  defp poll(conn, started, secret \\ nil) do
    {:ok, response} =
      call(conn, @identity, "PollLoginHandoff", %Id.PollLoginHandoffRequest{
        code: started.code,
        poll_secret: secret || started.poll_secret
      })

    response
  end

  defp view(conn, token, code),
    do:
      call(conn, @identity, "GetLoginHandoff", %Id.GetLoginHandoffRequest{code: code},
        token: token
      )

  defp approve(conn, token, code),
    do:
      call(conn, @identity, "ApproveLoginHandoff", %Id.ApproveLoginHandoffRequest{code: code},
        token: token
      )

  defp deny(conn, token, code),
    do:
      call(conn, @identity, "DenyLoginHandoff", %Id.DenyLoginHandoffRequest{code: code},
        token: token
      )

  defp login(conn) do
    {:ok, %{session: session}} =
      call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: "пароль-лисы"})

    session.token
  end

  test "новое устройство входит: сведения, подтверждение, сессия один раз; остальные сессии узнают",
       %{conn: conn, port: port} = ctx do
    other = login(conn)
    {watcher, _synced, _hello} = sync(port, other)
    {approver, _synced, _hello} = sync(port, ctx.user)

    started = start(conn)
    assert String.match?(started.code, ~r/^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{12}$/)
    assert started.expires_at_ms > System.os_time(:millisecond)
    assert %{status: :LOGIN_HANDOFF_STATUS_PENDING, session: nil} = poll(conn, started)

    # Сведения — по коду в том виде, как его набирают: группами, строчными.
    typed =
      started.code |> String.downcase() |> String.split_at(6) |> Tuple.to_list() |> Enum.join("-")

    assert {:ok, info} = view(conn, ctx.user, typed)
    assert info.device_name == "Ноутбук в библиотеке"
    assert info.client == %Common.ClientInfo{kind: :CLIENT_KIND_WEB, version: "0.9.1"}
    assert info.remote_ip =~ ~r/^10\./
    assert info.expires_at_ms == started.expires_at_ms

    assert {:ok, _} = approve(conn, ctx.user, started.code)

    assert %{status: :LOGIN_HANDOFF_STATUS_APPROVED, user: user, session: session} =
             poll(conn, started)

    assert user.user_id == ctx.user_id

    assert {:ok, %{account: account}} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: session.token)

    assert account.user.username == "fox"

    device = Repo.get!(Device, session.device_id)

    assert {device.name, device.client_kind, device.client_version} ==
             {"Ноутбук в библиотеке", :web, "0.9.1"}

    # Сессия — один раз.
    assert %{status: :LOGIN_HANDOFF_STATUS_EXPIRED, session: nil} = poll(conn, started)
    assert Repo.aggregate(LoginHandoff, :count) == 0

    # Остальным сессиям — кто вошёл; подтвердившей — нет.
    {_watcher, event} = next_ephemeral(watcher, :new_login)
    assert event.device_id == session.device_id
    assert event.device_name == "Ноутбук в библиотеке"
    assert event.remote_ip == info.remote_ip
    assert event.approved_by_device_id != 0
    assert {_approver, :timeout} = next_ephemeral(approver, :new_login, 300)

    # В журнал инстанса вход не пишется — как и вход паролем (Р317).
    assert Audit.entries(:instance) == []
  end

  test "любой вход — «Новый вход» остальным сессиям: пароль, код из приложения; новой — нет",
       %{conn: conn, port: port} = ctx do
    {watcher, _synced, _hello} = sync(port, ctx.user)

    {:ok, %{session: session}} =
      call(conn, @identity, "Login", %Id.LoginRequest{
        username: "fox",
        password: "пароль-лисы",
        device_name: "Рабочий ноутбук",
        client: %Common.ClientInfo{kind: :CLIENT_KIND_DESKTOP, version: "0.9.2"}
      })

    {watcher, event} = next_ephemeral(watcher, :new_login)
    assert event.device_id == session.device_id
    assert event.device_name == "Рабочий ноутбук"
    assert event.client == %Common.ClientInfo{kind: :CLIENT_KIND_DESKTOP, version: "0.9.2"}
    assert event.remote_ip =~ ~r/^10\./
    assert event.approved_by_device_id == 0

    # Сама новая сессия о своём входе не узнаёт.
    {fresh, _synced, _hello} = sync(port, session.token)
    assert {_fresh, :timeout} = next_ephemeral(fresh, :new_login, 300)

    # Вход с кодом из приложения: событие — после второго шага, не после пароля.
    secret = :crypto.strong_rand_bytes(20)

    # Код одного шага — один раз: второй шаг входа берёт следующий.
    code = fn offset -> Totp.code(secret, Totp.step(System.os_time(:second)) + offset) end

    {:ok, _} =
      call(
        conn,
        @identity,
        "EnableTotp",
        %Id.EnableTotpRequest{
          secret: Totp.encode_secret(secret),
          code: code.(0),
          confirmation: {:password, "пароль-лисы"}
        },
        token: ctx.user
      )

    {:ok, %{second_factor: challenge}} =
      call(conn, @identity, "Login", %Id.LoginRequest{
        username: "fox",
        password: "пароль-лисы",
        device_name: "Телефон"
      })

    assert {watcher, :timeout} = next_ephemeral(watcher, :new_login, 300)

    {:ok, %{session: second}} =
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: challenge.ticket,
        code: code.(1)
      })

    {_watcher, event} = next_ephemeral(watcher, :new_login)
    assert {event.device_id, event.device_name} == {second.device_id, "Телефон"}
    assert event.remote_ip =~ ~r/^10\./
  end

  test "подтвердить можно только после сведений и только тому, кто смотрел их последним", ctx do
    %{conn: conn} = ctx
    started = start(conn)

    assert {:error, "not_found", _, _} = approve(conn, ctx.user, started.code)

    assert {:ok, _} = view(conn, ctx.user, started.code)

    # Сведения посмотрел другой человек — подтвердить может теперь только он.
    assert {:ok, _} = view(conn, ctx.owner, started.code)
    assert {:error, "not_found", _, _} = approve(conn, ctx.user, started.code)
    assert %{status: :LOGIN_HANDOFF_STATUS_PENDING} = poll(conn, started)

    # Сведения по одному коду — не больше трёх раз.
    assert {:ok, _} = view(conn, ctx.user, started.code)
    assert {:error, "not_found", _, _} = view(conn, ctx.user, started.code)
  end

  test "отказ: новое устройство видит его, подтвердить после нельзя", ctx do
    %{conn: conn} = ctx
    started = start(conn)
    assert {:error, "not_found", _, _} = deny(conn, ctx.user, started.code)

    assert {:ok, _} = view(conn, ctx.user, started.code)
    assert {:ok, _} = deny(conn, ctx.user, started.code)
    assert %{status: :LOGIN_HANDOFF_STATUS_DENIED, session: nil} = poll(conn, started)
    assert {:error, "not_found", _, _} = approve(conn, ctx.user, started.code)
    assert {:error, "not_found", _, _} = view(conn, ctx.user, started.code)
  end

  test "чужой секрет опроса сессии не получает; отмена гасит просьбу", ctx do
    %{conn: conn} = ctx
    started = start(conn)
    {:ok, _} = view(conn, ctx.user, started.code)
    {:ok, _} = approve(conn, ctx.user, started.code)

    stranger = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    assert %{status: :LOGIN_HANDOFF_STATUS_EXPIRED, session: nil} = poll(conn, started, stranger)

    # Отмена с чужим секретом — ничего; со своим — просьбы нет.
    {:ok, _} =
      call(conn, @identity, "CancelLoginHandoff", %Id.CancelLoginHandoffRequest{
        code: started.code,
        poll_secret: stranger
      })

    assert Repo.aggregate(LoginHandoff, :count) == 1

    {:ok, _} =
      call(conn, @identity, "CancelLoginHandoff", %Id.CancelLoginHandoffRequest{
        code: started.code,
        poll_secret: started.poll_secret
      })

    assert %{status: :LOGIN_HANDOFF_STATUS_EXPIRED} = poll(conn, started)
  end

  test "подтвердившее устройство отозвали до опроса — подтверждение гаснет", ctx do
    %{conn: conn} = ctx
    approver = login(conn)
    started = start(conn)
    {:ok, _} = view(conn, approver, started.code)
    {:ok, _} = approve(conn, approver, started.code)

    {:ok, _} = call(conn, @identity, "Logout", %Id.LogoutRequest{}, token: approver)
    assert %{status: :LOGIN_HANDOFF_STATUS_EXPIRED, session: nil} = poll(conn, started)
  end

  test "после срока: опрос — истёк, сведений нет, уборка убирает", ctx do
    %{conn: conn} = ctx
    started = start(conn)

    Repo.update_all(LoginHandoff,
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
    )

    assert %{status: :LOGIN_HANDOFF_STATUS_EXPIRED} = poll(conn, started)
    assert {:error, "not_found", _, _} = view(conn, ctx.user, started.code)
    assert Handoff.sweep() == 1
    assert Repo.aggregate(from(h in LoginHandoff), :count) == 0
  end

  test "просьбы — в пределах частоты по адресу", %{conn: conn} do
    for _ <- 1..10, do: start(conn)

    assert {:error, "resource_exhausted", _, _} =
             call(conn, @identity, "StartLoginHandoff", %Id.StartLoginHandoffRequest{})
  end
end
