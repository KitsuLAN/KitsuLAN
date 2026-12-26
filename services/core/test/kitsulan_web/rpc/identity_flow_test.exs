defmodule KitsulanWeb.Rpc.IdentityFlowTest do
  # Код настройки — одно значение на узел (persistent_term): тест не параллельный.
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst

  @instance "kitsulan.instance.v1.InstanceService"
  @identity "kitsulan.identity.v1.IdentityService"
  @client %Common.ClientInfo{kind: :CLIENT_KIND_DESKTOP, version: "0.1.0"}

  setup :put_client_ip

  defp setup_instance(conn, overrides \\ []) do
    code = SetupCode.issue()

    request =
      struct!(
        %Inst.SetupInstanceRequest{
          setup_code: code,
          instance_name: "Лисья нора",
          admin_username: "admin",
          admin_password: "очень-длинный-пароль",
          admin_display_name: "Админ",
          device_name: "Ноутбук",
          client: @client
        },
        overrides
      )

    call(conn, @instance, "SetupInstance", request)
  end

  defp invite(conn, admin_token, max_uses \\ 1) do
    {:ok, %{code: code}} =
      call(
        conn,
        @instance,
        "CreateInstanceInvite",
        %Inst.CreateInstanceInviteRequest{max_uses: max_uses},
        token: admin_token
      )

    code
  end

  defp register(conn, username, invite, password \\ "пароль-пароль") do
    call(conn, @identity, "Register", %Id.RegisterRequest{
      username: username,
      password: password,
      display_name: String.capitalize(username),
      device_name: "Телефон",
      client: @client,
      instance_invite: invite
    })
  end

  describe "настройка инстанса" do
    test "лимит участников группы приходит в публичной конфигурации", %{conn: conn} do
      previous = Kitsulan.Instance.group_dm_limit()
      on_exit(fn -> Application.put_env(:kitsulan, :group_dm_limit, previous) end)
      Application.put_env(:kitsulan, :group_dm_limit, 4)
      {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      assert info.limits.max_group_dm_members == 4
      assert {:error, :limit} = Kitsulan.Direct.GroupPolicy.create(1, [2, 3, 4, 5])
    end

    test "до настройки: setup_required, регистрация закрыта", %{conn: conn} do
      {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})

      assert info.limits.max_group_dm_members == Kitsulan.Instance.group_dm_limit()
      assert info.setup_required
      assert info.registration == :REGISTRATION_MODE_INVITE_ONLY
      assert byte_size(info.instance.public_key) == 32

      # Р366: постквантовая половина ключа и связка — подпись Ed25519 ключа инстанса.
      assert byte_size(info.instance.mldsa44_public_key) == 1312

      assert :crypto.verify(
               :eddsa,
               :none,
               Kitsulan.Instance.Key.binding_message(
                 info.instance.public_key,
                 info.instance.mldsa44_public_key
               ),
               info.instance.key_binding,
               [info.instance.public_key, :ed25519]
             )

      assert info.min_protocol_version == 1
      # CDN не задан — статику раздаёт само ядро.
      assert info.static_url == ""

      assert {:error, "permission_denied", _, _} = register(conn, "vasya", "")
    end

    test "адрес статики — из настройки ядра (KITSULAN_STATIC_URL)", %{conn: conn} do
      previous = Application.get_env(:kitsulan, :static_url)
      Application.put_env(:kitsulan, :static_url, "https://cdn.example")
      on_exit(fn -> Application.put_env(:kitsulan, :static_url, previous) end)

      {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      assert info.static_url == "https://cdn.example"
    end

    test "неверный код не настраивает, верный — делает администратора", %{conn: conn} do
      SetupCode.issue()

      assert {:error, "permission_denied", _, _} =
               call(conn, @instance, "SetupInstance", %Inst.SetupInstanceRequest{
                 setup_code: "00000-00000",
                 instance_name: "x",
                 admin_username: "admin",
                 admin_password: "очень-длинный-пароль"
               })

      {:ok, setup} = setup_instance(conn)
      assert setup.admin.username == "admin"
      assert Bitwise.band(setup.admin.flags, 4) != 0
      assert length(setup.recovery_codes) == 10
      assert setup.session.token =~ ~r/\Akls_/

      {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      refute info.setup_required
      assert info.instance.name == "Лисья нора"

      # Повтор после настройки — отказ, даже со свежим кодом.
      assert {:error, "permission_denied", _, _} = setup_instance(conn)
    end
  end

  describe "регистрация по приглашению" do
    setup %{conn: conn} do
      {:ok, setup} = setup_instance(conn)
      {:ok, admin_token: setup.session.token}
    end

    test "без приглашения — отказ, с приглашением — учётная запись", %{conn: conn} = ctx do
      assert {:error, "permission_denied", detail, _} = register(conn, "vasya", "")
      assert [%{field: "instance_invite"}] = detail.field_violations

      code = invite(conn, ctx.admin_token)
      {:ok, registered} = register(conn, "Vasya", code)

      assert registered.user.username == "vasya"
      assert registered.user.user_id > 0
      assert length(registered.recovery_codes) == 10

      # Одноразовое приглашение исчерпано.
      assert {:error, "permission_denied", _, _} = register(conn, "petya", code)
    end

    test "имя пользователя занято и имя с кириллицей", %{conn: conn} = ctx do
      code = invite(conn, ctx.admin_token, 3)
      {:ok, _} = register(conn, "vasya", code)

      assert {:error, "already_exists", _, _} = register(conn, "VASYA", code)

      assert {:error, "invalid_argument", %Common.Error{field_violations: [%{field: "username"}]},
              _} =
               register(conn, "вася", code)
    end

    test "Idempotency-Key: повтор — тот же код, другое тело — ошибка", %{conn: conn} = ctx do
      headers = [{"idempotency-key", "0123456789abcdef0123456789abcdef"}]
      request = %Inst.CreateInstanceInviteRequest{max_uses: 5}
      opts = [token: ctx.admin_token, headers: headers]

      {:ok, first} = call(conn, @instance, "CreateInstanceInvite", request, opts)
      {:ok, again} = call(conn, @instance, "CreateInstanceInvite", request, opts)
      assert again.code == first.code

      assert {:error, "invalid_argument", _, _} =
               call(conn, @instance, "CreateInstanceInvite", %{request | max_uses: 6}, opts)
    end

    test "приглашения создаёт только администратор", %{conn: conn} = ctx do
      {:ok, user} = register(conn, "vasya", invite(conn, ctx.admin_token))

      assert {:error, "permission_denied", _, _} =
               call(conn, @instance, "CreateInstanceInvite", %Inst.CreateInstanceInviteRequest{},
                 token: user.session.token
               )
    end
  end

  describe "вход, восстановление, устройства" do
    # Своё имя пользователя на тест: попытки входа считаются по имени в общей для
    # узла таблице пределов и не должны копиться между тестами.
    setup %{conn: conn} do
      {:ok, setup} = setup_instance(conn)
      code = invite(conn, setup.session.token)
      username = "user#{System.unique_integer([:positive])}"
      {:ok, user} = register(conn, username, code, "старый-пароль")
      {:ok, user: user, username: username}
    end

    test "вход по паролю и учётная запись", %{conn: conn, username: username} do
      login = %Id.LoginRequest{
        username: String.upcase(username),
        password: "неверный",
        device_name: "ПК"
      }

      assert {:error, "unauthenticated", _, _} = call(conn, @identity, "Login", login)

      {:ok, logged} = call(conn, @identity, "Login", %{login | password: "старый-пароль"})

      {:ok, %{account: account}} =
        call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: logged.session.token)

      assert account.user.username == username
      assert [%{kind: :CREDENTIAL_KIND_PASSWORD}] = account.credentials
      assert account.recovery_codes_left == 10
    end

    test "код восстановления одноразовый и меняет пароль", %{
      conn: conn,
      user: user,
      username: username
    } do
      [code | _] = user.recovery_codes

      recover = %Id.RecoverWithCodeRequest{
        username: username,
        recovery_code: String.downcase(code),
        new_password: "новый-пароль",
        device_name: "Новый телефон"
      }

      {:ok, recovered} = call(conn, @identity, "RecoverWithCode", recover)
      assert recovered.recovery_codes_left == 9

      assert {:error, "unauthenticated", _, _} = call(conn, @identity, "RecoverWithCode", recover)

      # Смена пароля через восстановление закрыла прежнюю сессию, новая жива.
      assert {:error, "unauthenticated", _, _} =
               call(conn, @identity, "GetAccount", %Id.GetAccountRequest{},
                 token: user.session.token
               )

      assert {:ok, _} =
               call(conn, @identity, "GetAccount", %Id.GetAccountRequest{},
                 token: recovered.session.token
               )

      assert {:ok, _} =
               call(conn, @identity, "Login", %Id.LoginRequest{
                 username: username,
                 password: "новый-пароль"
               })
    end

    test "отзыв устройства и выход гасят токен", %{conn: conn, user: user, username: username} do
      {:ok, second} =
        call(conn, @identity, "Login", %Id.LoginRequest{
          username: username,
          password: "старый-пароль"
        })

      token = user.session.token

      {:ok, %{devices: devices}} =
        call(conn, @identity, "ListDevices", %Id.ListDevicesRequest{}, token: token)

      assert length(devices) == 2
      assert Enum.count(devices, & &1.current) == 1

      {:ok, _} =
        call(
          conn,
          @identity,
          "RevokeDevice",
          %Id.RevokeDeviceRequest{device_id: second.session.device_id},
          token: token
        )

      assert {:error, "unauthenticated", _, _} =
               call(conn, @identity, "GetAccount", %Id.GetAccountRequest{},
                 token: second.session.token
               )

      {:ok, _} = call(conn, @identity, "Logout", %Id.LogoutRequest{}, token: token)

      assert {:error, "unauthenticated", _, _} =
               call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: token)
    end

    test "перебор пароля упирается в предел", %{conn: conn, username: username} do
      login = %Id.LoginRequest{username: username, password: "неверный"}

      for _ <- 1..10 do
        assert {:error, "unauthenticated", _, _} = call(conn, @identity, "Login", login)
      end

      assert {:error, "resource_exhausted", detail, limited} =
               call(conn, @identity, "Login", login)

      assert detail.code == :ERROR_CODE_RATE_LIMITED
      assert detail.rate_limit_scope == :RATE_LIMIT_SCOPE_COMMAND
      assert detail.retry_after_ms > 0
      assert [_] = Plug.Conn.get_resp_header(limited, "retry-after")
    end

    test "после 10 неудач подряд — пауза, которая растёт; удачный вход её сбрасывает (Р151)",
         %{conn: conn, user: user, username: username} do
      login = %Id.LoginRequest{username: username, password: "неверный"}

      for _ <- 1..10 do
        assert {:error, "unauthenticated", _, _} = call(conn, @identity, "Login", login)
      end

      credential =
        Kitsulan.Repo.get_by!(Kitsulan.Identity.Credential,
          user_id: user.user.user_id,
          kind: :password
        )

      assert credential.failed_attempts == 10
      paused = DateTime.diff(credential.locked_until, DateTime.utc_now(), :millisecond)
      assert paused > 55_000 and paused <= 60_000

      # Пауза удваивается до часа.
      assert Enum.map([9, 10, 11, 12, 16, 30], &Kitsulan.Identity.pause_ms/1) ==
               [0, 60_000, 120_000, 240_000, 3_600_000, 3_600_000]

      # Пауза идёт — даже верный пароль не проверяется (окно предела по имени — сбросить).
      :ets.delete_all_objects(Kitsulan.RateLimit)
      right = %{login | password: "старый-пароль"}
      assert {:error, "resource_exhausted", detail, _} = call(conn, @identity, "Login", right)
      assert detail.rate_limit_scope == :RATE_LIMIT_SCOPE_COMMAND and detail.retry_after_ms > 0

      # Пауза кончилась — вход, счётчик и пауза сброшены.
      credential
      |> Ecto.Changeset.change(locked_until: DateTime.add(DateTime.utc_now(), -1, :second))
      |> Kitsulan.Repo.update!()

      assert {:ok, _} = call(conn, @identity, "Login", right)
      credential = Kitsulan.Repo.reload!(credential)
      assert {credential.failed_attempts, credential.locked_until} == {0, nil}
    end
  end

  describe "протокол Connect" do
    test "неизвестная процедура — unimplemented", %{conn: conn} do
      assert {:error, "unimplemented", nil, %{status: 404}} =
               call(conn, "kitsulan.nope.v1.NopeService", "Nope", %Id.LogoutRequest{})
    end

    test "без сессии — unauthenticated с деталью в Protobuf", %{conn: conn} do
      assert {:error, "unauthenticated", %Common.Error{code: :ERROR_CODE_UNAUTHENTICATED},
              %{status: 401}} =
               call(conn, @identity, "GetAccount", %Id.GetAccountRequest{})
    end

    test "не тот Content-Type — 415", %{conn: conn} do
      conn =
        conn
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> post("/rpc/#{@instance}/GetInstanceInfo", "{}")

      assert conn.status == 415
    end

    test "тело не разбирается — invalid_argument", %{conn: conn} do
      conn =
        conn
        |> Plug.Conn.put_req_header("content-type", "application/proto")
        |> post("/rpc/#{@instance}/GetInstanceInfo", <<0xFF, 0xFF, 0xFF>>)

      assert conn.status == 400
      assert %{"code" => "invalid_argument"} = JSON.decode!(conn.resp_body)
    end
  end
end
