defmodule KitsulanWeb.Rpc.PasskeyRelayFlowTest do
  @moduledoc "Р334: ответ ключа через ядро — просьба приложения, страница, ответ, опрос."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Identity.V1, as: Id
  alias KitsulanWeb.SoftPasskey

  @identity "kitsulan.identity.v1.IdentityService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :reset_limits]

  defp reset_limits(_ctx) do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
  end

  # Ключ человеку `token`: регистрация паролем напрямую.
  defp register(conn, token) do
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

    {:ok, _} =
      call(
        conn,
        @identity,
        "RegisterPasskey",
        %Id.RegisterPasskeyRequest{
          challenge: options.challenge,
          client_data_json: client_data,
          attestation_object: attestation,
          label: "Ноутбук",
          confirmation: {:password, "пароль-лисы"}
        },
        token: token
      )

    key
  end

  defp login_options(conn) do
    {:ok, %{options: options}} =
      call(conn, @identity, "GetPasskeyLoginOptions", %Id.GetPasskeyLoginOptionsRequest{})

    options
  end

  defp start(conn, options) do
    call(conn, @identity, "StartPasskeyRelay", %Id.StartPasskeyRelayRequest{
      options: options,
      device_name: "Ноутбук в KitsuLAN.app",
      client: %Common.ClientInfo{kind: :CLIENT_KIND_DESKTOP, version: "0.1.0"}
    })
  end

  defp poll(conn, started, secret \\ nil) do
    call(conn, @identity, "PollPasskeyRelay", %Id.PollPasskeyRelayRequest{
      code: started.code,
      poll_secret: secret || started.poll_secret
    })
  end

  defp view(conn, code),
    do: call(conn, @identity, "GetPasskeyRelay", %Id.GetPasskeyRelayRequest{code: code})

  defp complete(conn, code, response),
    do:
      call(conn, @identity, "CompletePasskeyRelay", %Id.CompletePasskeyRelayRequest{
        code: code,
        response: response
      })

  # Страница на другом устройстве: свой адрес.
  defp other_device(conn), do: %{conn | remote_ip: {10, 200, 1, 2}}

  defp assertion(map), do: struct!(Id.PasskeyAssertion, map)

  test "вход: просьба, страница со сведениями, ответ, опрос — ответ один раз и годится для входа",
       %{conn: conn} = ctx do
    key = register(conn, ctx.user)
    options = login_options(conn)

    assert {:ok, started} = start(conn, {:request, options})
    assert String.length(started.code) == 12
    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_PENDING}} = poll(conn, started)

    # Страница с того же адреса — без предупреждения; с другого — `same_address: false`.
    assert {:ok, seen} = view(conn, started.code)
    assert seen.same_address
    assert seen.options == {:request, options}
    assert seen.device_name == "Ноутбук в KitsuLAN.app"
    assert seen.client.kind == :CLIENT_KIND_DESKTOP

    page = other_device(conn)
    assert {:ok, %{same_address: false}} = view(page, String.downcase(started.code))

    signed = SoftPasskey.assert(key, options.challenge, count: 1)
    assert {:ok, _} = complete(page, started.code, {:assertion, assertion(signed)})

    # Второй ответ и сведения после ответа — кода уже нет.
    assert {:error, "not_found", _, _} =
             complete(page, started.code, {:assertion, assertion(signed)})

    assert {:error, "not_found", _, _} = view(page, started.code)

    # Чужой секрет ответа не получит.
    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_EXPIRED}} = poll(conn, started, "чужой")

    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_DONE, response: {:assertion, relayed}}} =
             poll(conn, started)

    assert relayed == assertion(signed)
    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_EXPIRED}} = poll(conn, started)

    # Ответ — в обычную команду входа.
    assert {:ok, %{user: user}} =
             call(conn, @identity, "LoginWithPasskey", %Id.LoginWithPasskeyRequest{
               assertion: relayed,
               device_name: "Ноутбук в KitsuLAN.app"
             })

    assert user.user_id == ctx.user_id
  end

  test "новый ключ: ответ на `create` через ядро и регистрация с паролем", %{conn: conn} = ctx do
    {:ok, options} =
      call(
        conn,
        @identity,
        "GetPasskeyRegistrationOptions",
        %Id.GetPasskeyRegistrationOptionsRequest{},
        token: ctx.user
      )

    creation = struct!(Id.PasskeyCreationOptions, Map.from_struct(options))
    assert {:ok, started} = start(conn, {:creation, creation})
    assert {:ok, %{options: {:creation, ^creation}}} = view(other_device(conn), started.code)

    key = SoftPasskey.new(options.user_handle)
    {client_data, attestation} = SoftPasskey.attest(key, options.challenge)

    response =
      {:attestation,
       %Id.PasskeyAttestation{
         challenge: options.challenge,
         credential_id: key.id,
         client_data_json: client_data,
         attestation_object: attestation,
         transports: ["internal"]
       }}

    # Ответ не того вида — отказ у поля; ответ на другой вызов — тоже.
    signed = SoftPasskey.assert(key, options.challenge)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "response"}]}, _} =
             complete(conn, started.code, {:assertion, assertion(signed)})

    {:attestation, attested} = response

    assert {:error, "invalid_argument", %{field_violations: [%{field: "response.challenge"}]}, _} =
             complete(conn, started.code, {:attestation, %{attested | challenge: "другой"}})

    assert {:ok, _} = complete(conn, started.code, response)

    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_DONE, response: {:attestation, relayed}}} =
             poll(conn, started)

    assert {:ok, %{credential: _}} =
             call(
               conn,
               @identity,
               "RegisterPasskey",
               %Id.RegisterPasskeyRequest{
                 challenge: relayed.challenge,
                 client_data_json: relayed.client_data_json,
                 attestation_object: relayed.attestation_object,
                 label: "Телефон",
                 confirmation: {:password, "пароль-лисы"}
               },
               token: ctx.user
             )
  end

  test "только свой живой вызов: чужие варианты и потраченный вызов — FAILED_PRECONDITION",
       %{conn: conn} = ctx do
    register(conn, ctx.user)

    forged = %Id.PasskeyRequestOptions{
      challenge: :crypto.strong_rand_bytes(32),
      rp_id: "localhost"
    }

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_CHALLENGE_EXPIRED}, _} =
             start(conn, {:request, forged})

    assert {:error, "invalid_argument", %{field_violations: [%{field: "options"}]}, _} =
             start(conn, nil)
  end

  test "сведения — не больше трёх раз; отмена гасит просьбу", %{conn: conn} = ctx do
    register(conn, ctx.user)
    {:ok, started} = start(conn, {:request, login_options(conn)})

    for _ <- 1..3, do: assert({:ok, _} = view(conn, started.code))
    assert {:error, "not_found", _, _} = view(conn, started.code)

    {:ok, again} = start(conn, {:request, login_options(conn)})

    assert {:ok, _} =
             call(conn, @identity, "CancelPasskeyRelay", %Id.CancelPasskeyRelayRequest{
               code: again.code,
               poll_secret: again.poll_secret
             })

    assert {:error, "not_found", _, _} = view(conn, again.code)
    assert {:ok, %{status: :PASSKEY_RELAY_STATUS_EXPIRED}} = poll(conn, again)
  end
end
