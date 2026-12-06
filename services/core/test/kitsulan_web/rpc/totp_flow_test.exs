defmodule KitsulanWeb.Rpc.TotpFlowTest do
  @moduledoc "Ш5.5а, Р153: вход с кодом из приложения — включение, два шага входа, повтор, выключение, П8–П12."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Admin, Audit, Repo}
  alias Kitsulan.Identity.{Credential, Totp}
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.V1, as: Inst
  alias KitsulanWeb.GatewayClient, as: Client

  @identity "kitsulan.identity.v1.IdentityService"
  @instance "kitsulan.instance.v1.InstanceService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :reset_limits]

  # Окно предела входа по имени — одно на прогон, а здесь «fox» входит часто.
  defp reset_limits(_ctx) do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
  end

  defp code(secret, offset \\ 0),
    do: Totp.code(secret, Totp.step(System.os_time(:second)) + offset)

  defp login(conn, username \\ "fox", password \\ "пароль-лисы"),
    do: call(conn, @identity, "Login", %Id.LoginRequest{username: username, password: password})

  defp second(conn, ticket, code),
    do:
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        code: code
      })

  defp enable(conn, token, secret, code, password \\ "пароль-лисы") do
    request = %Id.EnableTotpRequest{
      secret: Totp.encode_secret(secret),
      code: code,
      confirmation: {:password, password}
    }

    call(conn, @identity, "EnableTotp", request, token: token)
  end

  # Своим сессиям — `AccountSecurityUpdated`, долговечное (`seq` > 0).
  defp security_updated(client) do
    {client,
     %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:account_security_updated, event}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:account_security_updated, _}}}}, &1),
        2_000
      )

    assert seq > 0
    {client, event.totp_enabled}
  end

  defp rewind(user_id),
    do:
      Repo.update_all(from(c in Credential, where: c.user_id == ^user_id and c.kind == :totp),
        set: [totp_step: nil]
      )

  test "включить: пароль, секрет и первый код проверяет ядро; новые коды; повторно — нельзя",
       %{conn: conn, port: port} = ctx do
    secret = :crypto.strong_rand_bytes(20)
    {phone, %{totp_enabled: false}, _hello} = sync(port, ctx.user)

    assert {:error, "permission_denied", %{field_violations: [%{field: "password"}]}, _} =
             enable(conn, ctx.user, secret, code(secret), "не-тот")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "code"}]}, _} =
             enable(conn, ctx.user, secret, "000000")

    short = %Id.EnableTotpRequest{
      secret: "ABCDEF",
      code: "123456",
      confirmation: {:password, "пароль-лисы"}
    }

    assert {:error, "invalid_argument", %{field_violations: [%{field: "secret"}]}, _} =
             call(conn, @identity, "EnableTotp", short, token: ctx.user)

    {:ok, %{recovery_codes: codes}} = enable(conn, ctx.user, secret, code(secret))
    assert length(codes) == 10
    assert {phone, true} = security_updated(phone)

    assert {:error, "already_exists", _, _} = enable(conn, ctx.user, secret, code(secret, 1))

    {:ok, %{account: account}} =
      call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.user)

    assert account.totp_enabled
    assert :CREDENTIAL_KIND_TOTP in Enum.map(account.credentials, & &1.kind)

    {_client, synced, _hello} = sync(port, ctx.user)
    assert synced.totp_enabled

    rewind(ctx.user_id)
    disable = %Id.DisableTotpRequest{code: code(secret)}
    {:ok, _} = call(conn, @identity, "DisableTotp", disable, token: ctx.user)
    assert {_phone, false} = security_updated(phone)
  end

  test "вход в два шага: билет вместо сессии, код один раз, код восстановления, пауза",
       %{conn: conn} = ctx do
    secret = :crypto.strong_rand_bytes(20)

    # Шаг закреплён: смена 30-секундного окна посреди теста не сделает «тот же код» новым.
    step = Totp.step(System.os_time(:second))

    {:ok, %{recovery_codes: [recovery | _]}} =
      enable(conn, ctx.user, secret, Totp.code(secret, step))

    {:ok, %{session: nil, second_factor: %{ticket: ticket, expires_at_ms: expires}}} = login(conn)
    assert expires > System.os_time(:millisecond)

    # Код шага, принятого при включении, второй раз не проходит.
    assert {:error, "unauthenticated", _, _} = second(conn, ticket, Totp.code(secret, step))

    {:ok, %{session: %{token: token}, user: %{username: "fox"}}} =
      second(conn, ticket, Totp.code(secret, step + 1))

    assert {:ok, _} = call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: token)

    # Свой код восстановления — тоже второй шаг, один раз.
    {:ok, %{second_factor: %{ticket: ticket}}} = login(conn)
    assert {:ok, %{session: %{token: _}}} = second(conn, ticket, recovery)
    assert {:error, "unauthenticated", _, _} = second(conn, ticket, recovery)

    # Подделанный билет — нет.
    [payload, signature] = String.split(ticket, ".")

    assert {:error, "unauthenticated", _, _} =
             second(conn, payload <> "A." <> signature, code(secret, 1))

    # Билет версии 1 (до Р366, подпись ключом инстанса) больше не открывается.
    {2, user_id, expires_s, name, kind, version, changed_us} =
      :erlang.binary_to_term(Base.url_decode64!(payload, padding: false))

    old = :erlang.term_to_binary({1, user_id, expires_s, name, kind, version, changed_us})
    old_signature = Kitsulan.Instance.Key.sign(["kitsulan.login-ticket.v1\0", old])

    assert {:error, "unauthenticated", %{reason: :ERROR_REASON_LOGIN_TICKET_STALE}, _} =
             second(
               conn,
               Base.url_encode64(old, padding: false) <>
                 "." <> Base.url_encode64(old_signature, padding: false),
               code(secret, 1)
             )

    # Неверные подряд — пауза, и тогда верный код ждёт её конца.
    for _ <- 1..10, do: second(conn, ticket, "000000")
    rewind(ctx.user_id)
    assert {:error, "resource_exhausted", detail, _} = second(conn, ticket, code(secret))
    assert detail.retry_after_ms > 0
  end

  test "билет гаснет после смены пароля; отключённого не пускает", %{conn: conn} = ctx do
    secret = :crypto.strong_rand_bytes(20)
    {:ok, _} = enable(conn, ctx.user, secret, code(secret))
    rewind(ctx.user_id)

    {:ok, %{second_factor: %{ticket: ticket}}} = login(conn)

    change = %Id.ChangePasswordRequest{
      confirmation: {:current_password, "пароль-лисы"},
      new_password: "новый-пароль-лисы"
    }

    {:ok, _} = call(conn, @identity, "ChangePassword", change, token: ctx.user)
    assert {:error, "unauthenticated", _, _} = second(conn, ticket, code(secret))

    {:ok, %{second_factor: %{ticket: ticket}}} = login(conn, "fox", "новый-пароль-лисы")
    {:ok, _} = Admin.deactivate(:cli, ctx.user_id, "")
    assert {:error, "permission_denied", _, _} = second(conn, ticket, code(secret))
  end

  test "выключить — кодом; код сброса от администратора снимает TOTP (П11)",
       %{conn: conn} = ctx do
    secret = :crypto.strong_rand_bytes(20)
    {:ok, _} = enable(conn, ctx.user, secret, code(secret))

    disable = fn c ->
      call(conn, @identity, "DisableTotp", %Id.DisableTotpRequest{code: c}, token: ctx.user)
    end

    assert {:error, "permission_denied", %{field_violations: [%{field: "code"}]}, _} =
             disable.("000000")

    rewind(ctx.user_id)
    assert {:ok, _} = disable.(code(secret))
    assert {:error, "not_found", _, _} = disable.(code(secret))
    assert {:ok, %{session: %{token: _}}} = login(conn)

    # Снова включён — и потерян вместе с кодами: администратор сбрасывает доступ.
    {:ok, _} = enable(conn, ctx.user, secret, code(secret))
    {:ok, admin_code} = Admin.reset_access(:cli, ctx.user_id)

    recover = %Id.RecoverWithCodeRequest{
      username: "fox",
      recovery_code: admin_code,
      new_password: "новый-пароль-лисы"
    }

    assert {:ok, _} = call(conn, @identity, "RecoverWithCode", recover)
    assert {:ok, %{session: %{token: _}}} = login(conn, "fox", "новый-пароль-лисы")

    assert [
             %{kind: "user.totp_remove", target_id: user_id, changes: %{"totp" => [true, false]}}
             | _
           ] =
             Audit.instance_entries(3)

    assert user_id == ctx.user_id
  end

  test "«администратору — обязательно» (П12): админ-команды — после включения",
       %{conn: conn} = ctx do
    {:ok, true} = Admin.set_setting(:cli, "admin_totp_required", "on")

    list = fn ->
      call(conn, @instance, "ListUsers", %Inst.ListUsersRequest{}, token: ctx.owner)
    end

    assert {:error, "failed_precondition", _, _} = list.()
    # Обычная работа — как была.
    assert {:ok, _} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.owner)

    secret = :crypto.strong_rand_bytes(20)
    {:ok, _} = enable(conn, ctx.owner, secret, code(secret), "пароль-владельца")
    assert {:ok, %{users: users}} = list.()

    assert [{"owner", true}, {"fox", false}] ==
             Enum.map(users, &{&1.user.username, &1.totp_enabled})
  end
end
