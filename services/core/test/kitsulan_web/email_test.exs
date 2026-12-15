defmodule KitsulanWeb.EmailTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Identity.{Email, Mailer}
  alias Kitsulan.Repo
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]
  @password "пароль-лисы"
  @address "fox+game@example.org"
  setup do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
    old = Mailer.config()
    :persistent_term.put(Mailer, %{key: :crypto.strong_rand_bytes(32), test: self()})
    on_exit(fn -> :persistent_term.put(Mailer, old) end)
  end

  defp rpc(ctx, method, r, auth \\ true),
    do:
      call(
        ctx.conn,
        "kitsulan.identity.v1.IdentityService",
        method,
        r,
        if(auth, do: [token: ctx.user], else: [])
      )

  defp link(ctx, opts \\ %{}) do
    assert {:ok, _} =
             rpc(ctx, "BeginEmailChange", %Id.BeginEmailChangeRequest{
               address: @address,
               password: @password
             })

    assert_receive {:email, @address, "link", code}, 2000

    req =
      struct!(
        Id.UpdateEmailRequest,
        Map.merge(%{address: @address, password: @password, code: code}, opts)
      )

    assert {:ok, %{linked: true}} = rpc(ctx, "UpdateEmail", req)
    req
  end

  defp login(ctx, code \\ "", password \\ @password),
    do:
      rpc(
        ctx,
        "Login",
        %Id.LoginRequest{username: @address, password: password, email_code: code},
        false
      )

  defp reset(ctx),
    do: rpc(ctx, "RequestEmailReset", %Id.RequestEmailResetRequest{address: @address}, false)

  test "закрытая почта, однократное подтверждение, отключение, смена", ctx do
    req = link(ctx)
    assert {:error, _, _, _} = rpc(ctx, "UpdateEmail", req)

    assert {:ok, %{linked: true, recovery: false, check_ip: false}} =
             rpc(ctx, "GetEmailStatus", %Id.GetEmailStatusRequest{})

    assert [[lookup, sealed]] = Repo.query!("SELECT lookup,sealed FROM private_emails").rows
    assert byte_size(lookup) == 32 and byte_size(sealed) == 283
    refute String.contains?(sealed, @address)
    assert {:ok, %{session: %{}, user: %{username: "fox"}}} = login(ctx)
    assert {:ok, _} = reset(ctx)
    refute_receive {:email, _, _, _}, 100
    address = "another@example.org"

    assert {:ok, _} =
             rpc(ctx, "BeginEmailChange", %Id.BeginEmailChangeRequest{
               address: address,
               password: @password
             })

    assert_receive {:email, ^address, "link", code}, 2000
    assert {:ok, _} = rpc(ctx, "UpdateEmail", %{req | address: address, code: code})
    refute Email.user(@address)
    assert Email.user(address).id == ctx.user_id

    assert {:ok, %{linked: false}} =
             rpc(ctx, "UpdateEmail", %Id.UpdateEmailRequest{password: @password, remove: true})

    refute Email.user(address)
  end

  test "новый IP и срок, без хранения IP", ctx do
    link(ctx, %{check_ip: true})
    assert {:ok, %{email_code_required: true, session: nil}} = login(ctx)
    assert_receive {:email, @address, "ip", code}, 2000
    assert {:error, _} = Email.check_ip(ctx.user_id, "203.0.113.12", code)
    assert {:ok, %{session: %{}}} = login(ctx, code)
    assert {:ok, %{session: %{}}} = login(ctx)
    assert [[mac]] = Repo.query!("SELECT ip_mac FROM private_emails").rows
    assert byte_size(mac) == 32
    Repo.query!("UPDATE private_emails SET ip_until=now()")
    assert Email.sweep() == 1
    assert [[nil]] = Repo.query!("SELECT ip_mac FROM private_emails").rows
    assert {:ok, %{email_code_required: true}} = login(ctx)
    assert_receive {:email, @address, "ip", _}, 2000
  end

  test "сброс пароля отзывает сессии, не выдаёт новую и не принимает повтор", ctx do
    link(ctx, %{recovery: true})
    assert {:ok, _} = reset(ctx)
    assert_receive {:email, @address, "reset", code}, 2000

    r = %Id.ResetEmailPasswordRequest{
      address: @address,
      code: code,
      new_password: "другой-пароль"
    }

    assert {:ok, %Id.ResetEmailPasswordResponse{}} = rpc(ctx, "ResetEmailPassword", r, false)
    assert {:error, _, _, _} = rpc(ctx, "ResetEmailPassword", r, false)

    assert {:error, "unauthenticated", _, _} =
             rpc(ctx, "GetEmailStatus", %Id.GetEmailStatusRequest{})

    assert {:error, "unauthenticated", _, _} = login(ctx)
    assert {:ok, %{session: %{}}} = login(ctx, "", r.new_password)
  end

  test "сброс сохраняет второй фактор и не проходит без него", ctx do
    alias Kitsulan.Identity.Totp
    link(ctx, %{recovery: true})
    secret = :crypto.strong_rand_bytes(20)
    step = Totp.step(System.os_time(:second))

    assert {:ok, _} =
             rpc(ctx, "EnableTotp", %Id.EnableTotpRequest{
               secret: Totp.encode_secret(secret),
               code: Totp.code(secret, step),
               confirmation: {:password, @password}
             })

    assert {:ok, _} = reset(ctx)
    assert_receive {:email, @address, "reset", code}, 2000

    request = %Id.ResetEmailPasswordRequest{
      address: @address,
      code: code,
      new_password: "другой-пароль"
    }

    assert {:error, _, _, _} = rpc(ctx, "ResetEmailPassword", request, false)

    assert {:ok, _} =
             rpc(ctx, "ResetEmailPassword", %{request | totp: Totp.code(secret, step + 1)}, false)

    assert {:ok, %{session: nil, second_factor: %{}}} = login(ctx, "", request.new_password)
  end

  test "истечение кода и подмена адреса", ctx do
    assert {:ok, _} =
             rpc(ctx, "BeginEmailChange", %Id.BeginEmailChangeRequest{
               address: @address,
               password: @password
             })

    assert_receive {:email, @address, "link", code}, 2000
    req = %Id.UpdateEmailRequest{address: "other@example.org", password: @password, code: code}
    assert {:error, _, _, _} = rpc(ctx, "UpdateEmail", req)
    Repo.query!("UPDATE email_challenges SET expires_at=now()")
    assert {:error, _, _, _} = rpc(ctx, "UpdateEmail", %{req | address: @address})
    assert Email.sweep() == 1
  end

  test "админка запрашивает код для нового IP", ctx do
    owner = %{ctx | user: ctx.owner}
    password = "пароль-владельца"

    assert {:ok, _} =
             rpc(owner, "BeginEmailChange", %Id.BeginEmailChangeRequest{
               address: @address,
               password: password
             })

    assert_receive {:email, @address, "link", code}, 2000

    assert {:ok, _} =
             rpc(owner, "UpdateEmail", %Id.UpdateEmailRequest{
               address: @address,
               password: password,
               code: code,
               check_ip: true
             })

    params = %{"username" => "owner", "password" => password}
    assert html_response(post(ctx.conn, "/admin/login", params), 200) =~ ~s(name="email_code")
    assert_receive {:email, @address, "ip", ip_code}, 2000

    assert redirected_to(post(ctx.conn, "/admin/login", Map.put(params, "email_code", ip_code))) ==
             "/admin"
  end

  test "другой ключ и повреждение шифротекста не открывают адрес и не отменяют защиту IP", ctx do
    link(ctx, %{check_ip: true, recovery: true})
    config = Mailer.config()
    :persistent_term.put(Mailer, %{config | key: :crypto.strong_rand_bytes(32)})
    refute Email.user(@address)
    assert {:error, _} = Email.check_ip(ctx.user_id, "203.0.113.1", "")
    :persistent_term.put(Mailer, config)
    Repo.query!("UPDATE private_emails SET sealed=set_byte(sealed,13,255-get_byte(sealed,13))")
    assert {:error, _} = Email.check_ip(ctx.user_id, "203.0.113.1", "")
    assert {:ok, _} = reset(ctx)
    refute_receive {:email, _, _, _}, 100
  end

  test "SMTP выключен и адреса с инъекцией заголовков", ctx do
    refute Mailer.valid?("a@b.test\r\nBcc: other@c.test")
    :persistent_term.put(Mailer, nil)

    assert {:error, _, _, _} =
             rpc(ctx, "BeginEmailChange", %Id.BeginEmailChangeRequest{
               address: @address,
               password: @password
             })

    assert {:ok, _} = reset(ctx)
    assert {:error, "unauthenticated", _, _} = login(ctx)
  end
end
