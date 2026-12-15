defmodule KitsulanWeb.SelfServiceTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.{Identity, Repo}
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]
  @password "пароль-лисы"
  defp rpc(ctx, name, request, token),
    do:
      call(
        ctx.conn,
        "kitsulan.identity.v1.IdentityService",
        name,
        request,
        if(token, do: [token: token], else: [])
      )

  defp login(ctx) do
    {:ok, %{session: session}} =
      rpc(ctx, "Login", %Id.LoginRequest{username: "fox", password: @password}, nil)

    session
  end

  defp resume(ctx, ticket),
    do: rpc(ctx, "ReactivateAccount", %Id.ReactivateAccountRequest{ticket: ticket}, nil)

  defp disable(ctx),
    do: rpc(ctx, "DisableAccount", %Id.DisableAccountRequest{password: @password}, ctx.user)

  test "отзыв всех устройств, отдельное подтверждение и одноразовый билет", ctx do
    other = login(ctx)
    assert {:ok, _} = disable(ctx)
    assert :error = Identity.authenticate(ctx.user)
    assert :error = Identity.authenticate(other.token)
    a = login(ctx)
    assert a.token == ""
    assert a.reactivation_ticket != ""
    assert :error = Identity.authenticate(a.reactivation_ticket)
    b = login(ctx)
    assert {:ok, %{session: s}} = resume(ctx, a.reactivation_ticket)
    assert {:ok, _} = Identity.authenticate(s.token)
    assert :error = Identity.authenticate(a.reactivation_ticket)
    assert {:error, _, _, _} = resume(ctx, a.reactivation_ticket)
    assert {:error, _, _, _} = resume(ctx, b.reactivation_ticket)
    assert login(ctx).token != ""
  end

  test "истёкший билет и блокировка администратора", ctx do
    assert {:ok, _} = disable(ctx)
    a = login(ctx)
    Repo.query!("UPDATE devices SET reactivation_until=now() WHERE user_id=$1", [ctx.user_id])
    assert {:error, _, _, _} = resume(ctx, a.reactivation_ticket)
    b = login(ctx)
    Repo.query!("UPDATE users SET deactivated_at=now() WHERE id=$1", [ctx.user_id])
    assert {:error, _, _, _} = resume(ctx, b.reactivation_ticket)
  end

  test "запрет для владельца и последнего администратора", ctx do
    r = %Id.DisableAccountRequest{password: "пароль-владельца"}
    assert {:error, _, _, _} = rpc(ctx, "DisableAccount", r, ctx.owner)
    Repo.query!("UPDATE guilds SET owner_id=$1 WHERE owner_id=$2", [ctx.user_id, ctx.owner_id])
    assert {:error, _, _, _} = rpc(ctx, "DisableAccount", r, ctx.owner)
    assert {:error, _, _, _} = disable(ctx)
  end

  test "страницы принадлежат одной сессии, вложения без адресов и содержимого", ctx do
    Kitsulan.DataCase.as_owner(fn ->
      Repo.query!(
        "INSERT INTO messages (channel_id,id,author_id,content,created_pts,inserted_at) SELECT $1,i,$2,i::text,i,now() FROM generate_series(1,101) i",
        [ctx.public, ctx.user_id]
      )

      Repo.insert_all("message_attachments", [
        %{
          channel_id: ctx.public,
          message_id: 101,
          position: 0,
          author_id: ctx.user_id,
          guild_id: ctx.guild_id,
          namespace: "kitsulan:guild:#{ctx.guild_id}",
          blake3: :binary.copy(<<42>>, 32),
          name: "note.txt",
          size: 42,
          held_until: DateTime.utc_now(),
          pinned: false
        }
      ])
    end)

    {:ok, r} = rpc(ctx, "ExportAccount", %Id.ExportAccountRequest{password: @password}, ctx.user)
    assert length(Jason.decode!(r.messages_json)) == 100
    assert r.next_cursor != ""
    next = %Id.ExportAccountRequest{cursor: r.next_cursor}
    assert {:error, _, _, _} = rpc(ctx, "ExportAccount", next, ctx.owner)
    assert {:error, _, _, _} = rpc(ctx, "ExportAccount", next, login(ctx).token)
    assert {:ok, page} = rpc(ctx, "ExportAccount", next, ctx.user)
    assert page.next_cursor == ""
    assert page.account_json == ""

    assert [%{"content" => "101", "attachments" => [%{"name" => "note.txt", "size" => 42}]}] =
             Jason.decode!(page.messages_json)

    refute page.messages_json =~ "blake3"
    refute page.messages_json =~ "kitsulan:guild"
  end

  test "второй фактор обязателен для обеих операций", ctx do
    alias Kitsulan.Identity.{SecondFactor, Totp, User}
    key = :crypto.strong_rand_bytes(20)
    step = Totp.step(System.os_time(:second))

    {:ok, _} =
      SecondFactor.enable(
        Repo.get!(User, ctx.user_id),
        Totp.encode_secret(key),
        Totp.code(key, step),
        @password
      )

    assert {:error, _, _, _} = disable(ctx)

    assert {:error, _, _, _} =
             rpc(ctx, "ExportAccount", %Id.ExportAccountRequest{password: @password}, ctx.user)

    assert {:ok, _} = Identity.authenticate(ctx.user)
  end

  test "личный JSON, без чужих сообщений и данных для входа", ctx do
    {:ok, _} =
      Kitsulan.Instance.update_settings({:panel, ctx.owner_id}, %{allow_user_applications: true})

    {:ok, app} = Kitsulan.DeveloperApplications.create(ctx.user_id, "CI")
    {:ok, _} = Kitsulan.DeveloperApplications.create(ctx.owner_id, "Other")
    say(ctx.conn, ctx.user, ctx.public, "своё")
    say(ctx.conn, ctx.owner, ctx.public, "чужое")
    assert {:error, _, _, _} = rpc(ctx, "ExportAccount", %Id.ExportAccountRequest{}, ctx.user)

    assert {:error, _, _, _} =
             rpc(ctx, "ExportAccount", %Id.ExportAccountRequest{cursor: "bad"}, ctx.user)

    assert {:ok, r} =
             rpc(ctx, "ExportAccount", %Id.ExportAccountRequest{password: @password}, ctx.user)

    account = Jason.decode!(r.account_json)
    assert account["applications"] == [%{"id" => to_string(app.id), "name" => "CI"}]
    assert account["profile"]["id"] == to_string(ctx.user_id)
    assert Enum.any?(account["communities"], &(&1["id"] == to_string(ctx.guild_id)))
    refute r.account_json =~ ctx.user
    refute r.account_json =~ @password
    assert [%{"content" => "своё", "attachments" => []}] = Jason.decode!(r.messages_json)
    assert r.next_cursor == ""
  end
end
