defmodule KitsulanWeb.DomainConnectionTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    previous = Application.get_env(:kitsulan, :connection_dns_options)
    {:ok, pid} = Agent.start_link(fn -> %{} end)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    server = spawn_link(fn -> answer_txt(socket, pid) end)
    :ok = :gen_udp.controlling_process(socket, server)
    Application.put_env(:kitsulan, :connection_dns_options, nameservers: [{{127, 0, 0, 1}, port}])

    on_exit(fn ->
      :gen_udp.close(socket)

      if previous,
        do: Application.put_env(:kitsulan, :connection_dns_options, previous),
        else: Application.delete_env(:kitsulan, :connection_dns_options)
    end)

    %{dns: pid}
  end

  # Минимальный DNS-сервер для локальной проверки TXT, в том числе записи из нескольких строк.
  defp answer_txt(socket, pid) do
    case :gen_udp.recv(socket, 0) do
      {:ok, {ip, port, <<id::16, _flags::16, 1::16, 0::48, question::binary>>}} ->
        size = byte_size(question) - 5
        <<labels::binary-size(^size), 0, 16::16, 1::16>> = question
        name = for <<n, part::binary-size(n) <- labels>>, into: "", do: part <> "."
        records = Agent.get(pid, &Map.get(&1, name, []))

        answers =
          for parts <- records, into: "" do
            data = for part <- parts, into: "", do: <<length(part), List.to_string(part)::binary>>
            <<0xC00C::16, 16::16, 1::16, 0::32, byte_size(data)::16, data::binary>>
          end

        :ok =
          :gen_udp.send(
            socket,
            ip,
            port,
            <<id::16, 0x8180::16, 1::16, length(records)::16, 0::32, question::binary,
              answers::binary>>
          )

        answer_txt(socket, pid)

      {:error, :closed} ->
        :ok
    end
  end

  test "событие привязки приходит только владельцу и блокировка скрывает даже публичные домены",
       ctx do
    alias KitsulanWeb.GatewayClient, as: Client
    {phone, _, _} = sync(ctx.port, ctx.user)
    {peer, _, _} = sync(ctx.port, ctx.owner)
    id = link(ctx, "test.example.org")
    changed = &match?(%{kind: {:event, %{kind: {:connections_changed, _}}}}, &1)
    {phone, frame} = Client.recv_until(phone, changed)

    assert %{
             kind:
               {:event,
                %{kind: {:connections_changed, %{connections: [%{id: ^id, visibility_flags: 0}]}}}}
           } = frame

    assert {peer, :timeout} = Client.recv_until(peer, changed, 150)
    Client.close(phone)

    updated =
      &match?(
        %{kind: {:event, %{kind: {:user_updated, %{user: %{user_id: uid}}}}}}
        when uid == ctx.user_id,
        &1
      )

    assert {:ok, _} = update(ctx, id, 1)
    {peer, event} = Client.recv_until(peer, updated)
    assert updated.(event)
    assert [%{id: ^id}] = profile(ctx)
    assert {:ok, _} = update(ctx, id, 0)
    {peer, event} = Client.recv_until(peer, updated)
    assert updated.(event)
    assert profile(ctx) == []
    Client.close(peer)
    assert {:ok, _} = update(ctx, id, 2)
    assert profile(ctx) == []
    Kitsulan.Relationships.Friends.change(ctx.user_id, {:user_id, ctx.owner_id}, {:request, true})
    Kitsulan.Relationships.Friends.change(ctx.owner_id, {:user_id, ctx.user_id}, {:accept, true})
    assert [%{id: ^id}] = profile(ctx)
    assert {:ok, _} = update(ctx, id, 1)
    assert [%{id: ^id}] = profile(ctx)
    assert {:ok, _} = Kitsulan.Relationships.set_blocked(ctx.owner_id, ctx.user_id, true, 0)
    assert profile(ctx) == []
  end

  defp rpc(ctx, token, method, request),
    do: call(ctx.conn, "kitsulan.identity.v1.IdentityService", method, request, token: token)

  defp start(ctx, domain),
    do:
      rpc(ctx, ctx.user, "BeginDomainConnection", %Id.BeginDomainConnectionRequest{domain: domain})

  defp publish(ctx, c),
    do:
      Agent.update(
        ctx.dns,
        &Map.put(&1, "_kitsulan." <> c.domain <> ".", [
          [~c"other"],
          [~c"kitsulan-verification=", String.to_charlist(c.token)]
        ])
      )

  defp verify(ctx, c),
    do:
      rpc(ctx, ctx.user, "VerifyDomainConnection", %Id.VerifyDomainConnectionRequest{
        initiation_token: c.initiation_token
      })

  defp link(ctx, domain) do
    {:ok, c} = start(ctx, domain)
    publish(ctx, c)
    {:ok, %{connection: item}} = verify(ctx, c)
    item.id
  end

  defp profile(ctx) do
    {:ok, profile} =
      rpc(ctx, ctx.owner, "GetUserProfile", %Id.GetUserProfileRequest{user_id: ctx.user_id})

    profile.connections
  end

  defp update(ctx, id, flags),
    do:
      rpc(ctx, ctx.user, "UpdateConnection", %Id.UpdateConnectionRequest{
        id: id,
        visibility_flags: flags
      })

  test "проверка точного TXT, замена кода, срок, привязка к пользователю и одноразовость", ctx do
    for invalid <- [
          "https://example.org",
          "a..com",
          "127.0.0.1",
          "user@example.org",
          "foo.local:80",
          String.duplicate("x", 64) <> ".org"
        ] do
      assert {:error, "invalid_argument", _, _} = start(ctx, invalid)
    end

    {:ok, first} = start(ctx, "Example.Org.")
    assert first.domain == "example.org"
    assert {:error, "invalid_argument", _, _} = verify(ctx, first)
    publish(ctx, first)
    {:ok, second} = start(ctx, first.domain)
    assert {:error, "invalid_argument", _, _} = verify(ctx, first)
    assert {:error, "invalid_argument", _, _} = verify(ctx, second)
    publish(ctx, second)
    assert {:error, "invalid_argument", _, _} = verify(%{ctx | user: ctx.owner}, second)

    assert {:ok, %{connection: %{visibility_flags: 0, url: "https://example.org"}}} =
             verify(ctx, second)

    assert {:error, "invalid_argument", _, _} = verify(ctx, second)
    other = %{ctx | user: ctx.owner}
    {:ok, dup} = start(other, first.domain)
    publish(ctx, dup)
    assert {:error, "invalid_argument", _, _} = verify(other, dup)
    {:ok, expired} = start(ctx, "expired.org")
    publish(ctx, expired)

    Repo.query!(
      "UPDATE domain_challenges SET expires_at=now()-interval '1 minute' WHERE user_id=$1",
      [ctx.user_id]
    )

    assert {:error, "invalid_argument", _, _} = verify(ctx, expired)
  end

  test "общая аудитория ограничивает даже публичную привязку", ctx do
    id = link(ctx, "public.example.org")
    assert {:ok, _} = update(ctx, id, 1)
    assert [%{id: ^id}] = profile(ctx)

    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.settings.v1.SettingsService",
               "SetUserSettings",
               %Kitsulan.Settings.V1.SetUserSettingsRequest{profile_privacy: 2},
               token: ctx.user
             )

    assert profile(ctx) == []
  end

  test "видимость, порядок, чужое управление и снятие", ctx do
    a = link(ctx, "a.example.org")
    b = link(ctx, "b.example.org")
    assert profile(ctx) == []
    assert {:error, "not_found", _, _} = update(%{ctx | user: ctx.owner}, a, 1)
    assert {:error, "invalid_argument", _, _} = update(ctx, a, 8)
    assert {:ok, _} = update(ctx, a, 2)
    assert profile(ctx) == []
    assert {:ok, _} = update(ctx, b, 4)
    assert [%{id: ^b, sort_order: 0, visibility_flags: 0}] = profile(ctx)
    assert {:ok, _} = update(ctx, a, 1)

    order = fn ids ->
      rpc(ctx, ctx.user, "ReorderConnections", %Id.ReorderConnectionsRequest{ids: ids})
    end

    assert {:error, "invalid_argument", _, _} = order.([a, a])
    assert {:ok, _} = order.([b, a])
    assert [%{id: ^b}, %{id: ^a}] = profile(ctx)

    remove = fn token ->
      rpc(ctx, token, "RemoveConnection", %Id.RemoveConnectionRequest{id: b})
    end

    assert {:ok, _} = remove.(ctx.owner)

    assert {:ok, %{connections: [%{id: ^b}, %{id: ^a}]}} =
             rpc(ctx, ctx.user, "ListConnections", %Id.ListConnectionsRequest{})

    assert {:ok, _} = remove.(ctx.user)
    assert [%{id: ^a, sort_order: 0}] = profile(ctx)
  end
end
