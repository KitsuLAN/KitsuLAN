defmodule KitsulanWeb.Rpc.PasskeyFlowTest do
  @moduledoc "Ш5.5, Р29: passkey — регистрация, вход без имени, подтверждение и смена пароля ключом."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Identity.{Credential, Totp}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Repo
  alias KitsulanWeb.SoftPasskey

  @identity "kitsulan.identity.v1.IdentityService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :reset_limits]

  defp reset_limits(_ctx) do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
  end

  defp assertion(map), do: struct!(Id.PasskeyAssertion, map)

  # Зарегистрировать программный ключ человеку `token`; ответ — ключ и строка способа входа.
  defp register(conn, token, label \\ "Ноутбук", password \\ "пароль-лисы") do
    {:ok, options} =
      call(
        conn,
        @identity,
        "GetPasskeyRegistrationOptions",
        %Id.GetPasskeyRegistrationOptionsRequest{},
        token: token
      )

    key = SoftPasskey.new(options.user_handle)
    {client_data, attestation} = SoftPasskey.attest(key, options.challenge)

    request = %Id.RegisterPasskeyRequest{
      challenge: options.challenge,
      client_data_json: client_data,
      attestation_object: attestation,
      label: label,
      confirmation: {:password, password}
    }

    {:ok, %{credential: credential}} =
      call(conn, @identity, "RegisterPasskey", request, token: token)

    {key, credential}
  end

  defp login_options(conn) do
    {:ok, %{options: options}} =
      call(conn, @identity, "GetPasskeyLoginOptions", %Id.GetPasskeyLoginOptionsRequest{})

    options
  end

  defp login(conn, assertion) do
    call(conn, @identity, "LoginWithPasskey", %Id.LoginWithPasskeyRequest{
      assertion: assertion(assertion),
      device_name: "Телефон"
    })
  end

  defp confirm_options(conn, token) do
    {:ok, %{options: options}} =
      call(conn, @identity, "GetPasskeyConfirmOptions", %Id.GetPasskeyConfirmOptionsRequest{},
        token: token
      )

    options
  end

  test "регистрация: варианты, ключ с паролем, список, повтор того же ключа — нельзя",
       %{conn: conn} = ctx do
    {:ok, options} =
      call(
        conn,
        @identity,
        "GetPasskeyRegistrationOptions",
        %Id.GetPasskeyRegistrationOptionsRequest{},
        token: ctx.user
      )

    assert options.rp_id == "localhost"
    assert options.rp_name == "Нора"
    assert options.user_handle == <<ctx.user_id::64>>
    assert options.user_name == "fox"
    assert options.exclude_credential_ids == []
    assert byte_size(options.challenge) == 32

    # Неверный пароль — отказ, вызов не тратится.
    key = SoftPasskey.new(options.user_handle)
    {client_data, attestation} = SoftPasskey.attest(key, options.challenge)

    request = %Id.RegisterPasskeyRequest{
      challenge: options.challenge,
      client_data_json: client_data,
      attestation_object: attestation,
      label: "  Ноутбук  ",
      confirmation: {:password, "не-тот"}
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @identity, "RegisterPasskey", request, token: ctx.user)

    # Без имени — отказ у поля: своего имени ядро не придумывает; вызов не тратится.
    assert {:error, "invalid_argument", %{field_violations: [violation]}, _} =
             call(
               conn,
               @identity,
               "RegisterPasskey",
               %{request | label: "  ", confirmation: {:password, "пароль-лисы"}},
               token: ctx.user
             )

    assert {violation.field, violation.reason} == {"label", :FIELD_REASON_REQUIRED}

    assert {:ok, %{credential: credential}} =
             call(
               conn,
               @identity,
               "RegisterPasskey",
               %{request | confirmation: {:password, "пароль-лисы"}},
               token: ctx.user
             )

    assert credential.kind == :CREDENTIAL_KIND_PASSKEY
    assert credential.label == "Ноутбук"
    assert credential.can_login and credential.can_recover

    {:ok, %{account: account}} =
      call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.user)

    assert Enum.any?(account.credentials, &(&1.credential_id == credential.credential_id))

    {:ok, again} =
      call(
        conn,
        @identity,
        "GetPasskeyRegistrationOptions",
        %Id.GetPasskeyRegistrationOptionsRequest{},
        token: ctx.user
      )

    assert again.exclude_credential_ids == [key.id]

    # Тот же ключ второй раз — ALREADY_EXISTS; вызов прежней регистрации уже потрачен.
    {client_data, attestation} = SoftPasskey.attest(key, again.challenge)

    assert {:error, "already_exists", _, _} =
             call(
               conn,
               @identity,
               "RegisterPasskey",
               %{
                 request
                 | challenge: again.challenge,
                   client_data_json: client_data,
                   attestation_object: attestation,
                   confirmation: {:password, "пароль-лисы"}
               },
               token: ctx.user
             )

    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @identity,
               "RegisterPasskey",
               %{request | confirmation: {:password, "пароль-лисы"}},
               token: ctx.user
             )
  end

  test "вход без имени: сессия без кода из приложения; вызов — один раз; копия ключа — отказ",
       %{conn: conn, port: port} = ctx do
    {key, _credential} = register(conn, ctx.user)
    {watcher, _synced, _hello} = sync(port, ctx.user)

    # Код из приложения включён — ключ его не спрашивает: он сам проверил человека.
    secret = :crypto.strong_rand_bytes(20)

    {:ok, _} =
      call(
        conn,
        @identity,
        "EnableTotp",
        %Id.EnableTotpRequest{
          secret: Totp.encode_secret(secret),
          code: Totp.code(secret, Totp.step(System.os_time(:second))),
          confirmation: {:password, "пароль-лисы"}
        },
        token: ctx.user
      )

    options = login_options(conn)
    assert options.rp_id == "localhost"
    assert options.allow_credential_ids == []

    signed = SoftPasskey.assert(key, options.challenge, count: 5)
    assert {:ok, %{user: user, session: session}} = login(conn, signed)
    assert user.user_id == ctx.user_id

    # Остальные сессии узнают о входе ключом (Р317).
    {_watcher, event} = next_ephemeral(watcher, :new_login)
    assert {event.device_id, event.device_name} == {session.device_id, "Телефон"}

    assert {:ok, _} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: session.token)

    # Тот же ответ второй раз — вызов уже потрачен.
    assert {:error, "unauthenticated", _, _} = login(conn, signed)

    # Счётчик не вырос — копия ключа.
    copy = SoftPasskey.assert(key, login_options(conn).challenge, count: 5)
    assert {:error, "permission_denied", _, _} = login(conn, copy)

    # Чужая страница или ключ без проверки человека — отказ.
    phishing =
      SoftPasskey.assert(key, login_options(conn).challenge,
        count: 6,
        origin: "https://evil.example"
      )

    assert {:error, "unauthenticated", _, _} = login(conn, phishing)

    unverified = SoftPasskey.assert(key, login_options(conn).challenge, count: 7, verified: false)
    assert {:error, "unauthenticated", _, _} = login(conn, unverified)

    assert {:ok, _} =
             login(conn, SoftPasskey.assert(key, login_options(conn).challenge, count: 8))
  end

  test "незнакомый ключ и отключённый человек не входят", %{conn: conn} = ctx do
    {key, _credential} = register(conn, ctx.user)

    stranger = SoftPasskey.new(<<ctx.user_id::64>>)

    assert {:error, "unauthenticated", _, _} =
             login(conn, SoftPasskey.assert(stranger, login_options(conn).challenge))

    Repo.update_all(from(u in Kitsulan.Identity.User, where: u.id == ^ctx.user_id),
      set: [deactivated_at: DateTime.utc_now()]
    )

    assert {:error, "permission_denied", _, _} =
             login(conn, SoftPasskey.assert(key, login_options(conn).challenge))
  end

  test "смена пароля ключом вместо текущего — только ключом для восстановления",
       %{conn: conn} = ctx do
    {key, credential} = register(conn, ctx.user)

    {:ok, %{session: other}} =
      call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: "пароль-лисы"})

    options = confirm_options(conn, ctx.user)
    assert options.allow_credential_ids == [key.id]

    change = fn passkey ->
      call(
        conn,
        @identity,
        "ChangePassword",
        %Id.ChangePasswordRequest{
          new_password: "новый-пароль-лисы",
          confirmation: {:passkey, assertion(passkey)}
        },
        token: ctx.user
      )
    end

    # Ключ, которым нельзя восстанавливать доступ, пароль не меняет.
    Repo.update_all(from(c in Credential, where: c.id == ^credential.credential_id),
      set: [can_recover: false]
    )

    assert {:error, "permission_denied", %{field_violations: [%{field: "passkey"}]}, _} =
             change.(SoftPasskey.assert(key, options.challenge, count: 1))

    Repo.update_all(from(c in Credential, where: c.id == ^credential.credential_id),
      set: [can_recover: true]
    )

    assert {:ok, %{revoked_devices: 1}} =
             change.(SoftPasskey.assert(key, confirm_options(conn, ctx.user).challenge, count: 2))

    assert {:error, "unauthenticated", _, _} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: other.token)

    assert {:ok, _} =
             call(conn, @identity, "Login", %Id.LoginRequest{
               username: "fox",
               password: "новый-пароль-лисы"
             })

    # Вызов подтверждения — только своему ключу: чужой человек его не потратит.
    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @identity,
               "GetPasskeyConfirmOptions",
               %Id.GetPasskeyConfirmOptionsRequest{},
               token: ctx.owner
             )
  end

  test "свои сессии знают ключи: в Synced и событием при каждом изменении",
       %{conn: conn, port: port} = ctx do
    {client, synced, _hello} = sync(port, ctx.user)
    assert synced.passkeys == []

    {_key, credential} = register(conn, ctx.user, "Телефон")
    {client, event} = next_event(client)

    assert {:event,
            %{
              kind:
                {:account_security_updated,
                 %{passkeys: [%{label: "Телефон"}], totp_enabled: false}}
            }} = event.kind

    {:ok, _} =
      call(
        conn,
        @identity,
        "RenamePasskey",
        %Id.RenamePasskeyRequest{
          credential_id: credential.credential_id,
          label: "Старый телефон"
        },
        token: ctx.user
      )

    {_client, event} = next_event(client)

    assert {:event,
            %{kind: {:account_security_updated, %{passkeys: [%{label: "Старый телефон"}]}}}} =
             event.kind

    {_other, synced, _hello} = sync(port, ctx.user)
    assert [%{credential_id: id, kind: :CREDENTIAL_KIND_PASSKEY}] = synced.passkeys
    assert id == credential.credential_id
  end

  test "переименовать и удалить свой ключ; удаление — с подтверждением ключом",
       %{conn: conn} = ctx do
    {key, credential} = register(conn, ctx.user)
    id = credential.credential_id

    assert {:ok, %{credential: %{label: "Рабочий"}}} =
             call(
               conn,
               @identity,
               "RenamePasskey",
               %Id.RenamePasskeyRequest{credential_id: id, label: "Рабочий"},
               token: ctx.user
             )

    assert {:error, "not_found", _, _} =
             call(
               conn,
               @identity,
               "RenamePasskey",
               %Id.RenamePasskeyRequest{credential_id: id, label: "Чужой"},
               token: ctx.owner
             )

    # Пустое имя не стирает старое — отказ у поля.
    assert {:error, "invalid_argument", %{field_violations: [%{reason: :FIELD_REASON_REQUIRED}]},
            _} =
             call(
               conn,
               @identity,
               "RenamePasskey",
               %Id.RenamePasskeyRequest{credential_id: id, label: ""},
               token: ctx.user
             )

    signed = SoftPasskey.assert(key, confirm_options(conn, ctx.user).challenge, count: 1)

    assert {:ok, _} =
             call(
               conn,
               @identity,
               "DeletePasskey",
               %Id.DeletePasskeyRequest{
                 credential_id: id,
                 confirmation: {:passkey, assertion(signed)}
               },
               token: ctx.user
             )

    assert Repo.aggregate(from(c in Credential, where: c.kind == :passkey), :count) == 0

    assert {:error, "unauthenticated", _, _} =
             login(conn, SoftPasskey.assert(key, login_options(conn).challenge, count: 2))
  end

  test "инстанс по голому IP ключей не знает", %{conn: conn} = ctx do
    previous = Application.get_env(:kitsulan, :passkeys)
    Application.put_env(:kitsulan, :passkeys, nil)
    on_exit(fn -> Application.put_env(:kitsulan, :passkeys, previous) end)

    {:ok, %{instance: info}} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    refute info.passkeys

    assert {:error, "failed_precondition", _, _} =
             call(conn, @identity, "GetPasskeyLoginOptions", %Id.GetPasskeyLoginOptionsRequest{})

    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @identity,
               "GetPasskeyRegistrationOptions",
               %Id.GetPasskeyRegistrationOptionsRequest{},
               token: ctx.user
             )
  end

  test "Р407: вход администратора с ключом после пароля", %{conn: conn} = ctx do
    pwd = "пароль-владельца"
    {key, _} = register(conn, ctx.owner, "Ключ", pwd)

    {:ok, _} =
      call(
        conn,
        @identity,
        "SetPasskeySecondFactor",
        %Id.SetPasskeySecondFactorRequest{enabled: true, confirmation: {:password, pwd}},
        token: ctx.owner
      )

    page =
      post(conn, "/admin/login", %{"username" => "owner", "password" => pwd})
      |> html_response(200)

    assert page =~ "Подтверждение входа"
    assert page =~ "Подтвердить ключом доступа"
    refute page =~ "Код из приложения"
    [_, options] = Regex.run(~r/data-passkey="([^"]+)"/, page)
    [_, ticket] = Regex.run(~r/name="ticket" value="([^"]+)"/, page)
    %{"challenge" => encoded} = options |> Base.url_decode64!(padding: false) |> Jason.decode!()

    fields =
      SoftPasskey.assert(key, Base.url_decode64!(encoded, padding: false))
      |> Map.new(fn {k, v} -> {Atom.to_string(k), Base.url_encode64(v, padding: false)} end)

    params = %{"ticket" => ticket, "code" => "", "passkey" => fields}
    assert redirected_to(post(conn, "/admin/login/code", params)) == "/admin"
    assert html_response(post(conn, "/admin/login/code", params), 401) =~ "data-passkey"
  end

  test "Р407: второй шаг привязан к билету, чужое назначение и повтор не проходят",
       %{conn: conn} = ctx do
    proof = {:password, "пароль-лисы"}
    setting = %Id.SetPasskeySecondFactorRequest{enabled: true, confirmation: proof}
    toggle = fn r -> call(conn, @identity, "SetPasskeySecondFactor", r, token: ctx.user) end
    assert {:error, "failed_precondition", _, _} = toggle.(setting)
    {key, cred} = register(conn, ctx.user)
    assert {:error, "permission_denied", _, _} = toggle.(%{setting | confirmation: nil})
    {:ok, %{backup_codes: codes}} = toggle.(setting)
    assert length(codes) == 10

    password = fn ->
      call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: "пароль-лисы"})
    end

    {:ok, %{session: nil, second_factor: %{ticket: first, passkey: true, totp: false}}} =
      password.()

    {:ok, %{second_factor: %{ticket: other}}} = password.()
    refute first == other

    options = fn ->
      {:ok, %{options: options}} =
        call(conn, @identity, "GetPasskeyLoginOptions", %Id.GetPasskeyLoginOptionsRequest{
          ticket: first
        })

      assert length(options.allow_credential_ids) == 1
      options.challenge
    end

    finish = fn ticket, response ->
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        passkey: assertion(response)
      })
    end

    signed = SoftPasskey.assert(key, options.(), count: 1)
    assert {:error, "unauthenticated", _, _} = login(conn, signed)
    assert {:error, "unauthenticated", _, _} = finish.(other, signed)
    assert {:ok, %{session: %{}}} = finish.(first, signed)
    assert {:error, "unauthenticated", _, _} = finish.(first, signed)

    assert {:error, "unauthenticated", _, _} =
             finish.(first, SoftPasskey.assert(key, options.(), verified: false, count: 2))

    assert {:ok, %{session: %{}}} =
             login(conn, SoftPasskey.assert(key, login_options(conn).challenge, count: 3))

    {:ok, _} =
      call(
        conn,
        @identity,
        "DeletePasskey",
        %Id.DeletePasskeyRequest{credential_id: cred.credential_id, confirmation: proof},
        token: ctx.user
      )

    assert {:ok, %{second_factor: nil, session: %{}}} = password.()

    assert [[0]] ==
             Repo.query!("SELECT count(*) FROM mfa_backup_codes WHERE user_id=$1", [ctx.user_id]).rows
  end

  test "Р407: отдельные наборы, перевыпуск и отключение", %{conn: conn} = ctx do
    proof = {:password, "пароль-лисы"}
    {_, _} = register(conn, ctx.user)

    {:ok, %{recovery_codes: [recovery | _]}} =
      call(
        conn,
        @identity,
        "RegenerateRecoveryCodes",
        %Id.RegenerateRecoveryCodesRequest{confirmation: proof},
        token: ctx.user
      )

    setting = %Id.SetPasskeySecondFactorRequest{enabled: true, confirmation: proof}

    {:ok, %{backup_codes: [old | _]}} =
      call(conn, @identity, "SetPasskeySecondFactor", setting, token: ctx.user)

    {:ok, %{backup_codes: [fresh | _]}} =
      call(
        conn,
        @identity,
        "RegenerateBackupCodes",
        %Id.RegenerateBackupCodesRequest{confirmation: proof},
        token: ctx.user
      )

    {:ok, %{second_factor: %{ticket: ticket}}} =
      call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: "пароль-лисы"})

    second = fn code ->
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        code: code
      })
    end

    assert {:error, "unauthenticated", _, _} = second.(recovery)
    assert {:error, "unauthenticated", _, _} = second.(old)

    assert {:error, "unauthenticated", _, _} =
             call(conn, @identity, "RecoverWithCode", %Id.RecoverWithCodeRequest{
               username: "fox",
               recovery_code: fresh
             })

    assert {:ok, %{session: %{}}} = second.(String.downcase(fresh))
    assert {:error, "unauthenticated", _, _} = second.(fresh)

    assert {:ok, _} =
             call(conn, @identity, "SetPasskeySecondFactor", %{setting | enabled: false},
               token: ctx.user
             )

    assert {:ok, %{session: %{}}} =
             call(conn, @identity, "RecoverWithCode", %Id.RecoverWithCodeRequest{
               username: "fox",
               recovery_code: recovery,
               new_password: "другой-пароль-лисы"
             })
  end

  test "два способа доступны одновременно, отключение TOTP оставляет ключ и резервные коды",
       %{conn: conn} = ctx do
    proof = {:password, "пароль-лисы"}
    {key, _} = register(conn, ctx.user)

    {:ok, _} =
      call(
        conn,
        @identity,
        "SetPasskeySecondFactor",
        %Id.SetPasskeySecondFactorRequest{enabled: true, confirmation: proof},
        token: ctx.user
      )

    secret = :crypto.strong_rand_bytes(20)
    step = Totp.step(System.os_time(:second))

    {:ok, %{backup_codes: [backup | _]}} =
      call(
        conn,
        @identity,
        "EnableTotp",
        %Id.EnableTotpRequest{
          secret: Totp.encode_secret(secret),
          code: Totp.code(secret, step - 1),
          confirmation: proof
        },
        token: ctx.user
      )

    begin = fn ->
      {:ok, %{session: nil, second_factor: factor}} =
        call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: "пароль-лисы"})

      factor
    end

    %{ticket: ticket, passkey: true, totp: true} = begin.()

    {:ok, %{session: %{}}} =
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        code: Totp.code(secret, step)
      })

    %{ticket: ticket} = begin.()

    {:ok, %{options: options}} =
      call(conn, @identity, "GetPasskeyLoginOptions", %Id.GetPasskeyLoginOptionsRequest{
        ticket: ticket
      })

    {:ok, %{session: %{}}} =
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        passkey: assertion(SoftPasskey.assert(key, options.challenge, count: 1))
      })

    assert {:error, "permission_denied", _, _} =
             call(conn, @identity, "DisableTotp", %Id.DisableTotpRequest{code: backup},
               token: ctx.user
             )

    {:ok, _} =
      call(
        conn,
        @identity,
        "DisableTotp",
        %Id.DisableTotpRequest{code: Totp.code(secret, step + 1)},
        token: ctx.user
      )

    %{ticket: ticket, passkey: true, totp: false} = begin.()

    {:ok, %{session: %{}}} =
      call(conn, @identity, "LoginSecondFactor", %Id.LoginSecondFactorRequest{
        ticket: ticket,
        code: backup
      })
  end
end
