# Поддельный Kitsunebi для картинок профиля: ответ на ссылку — по первым двум знакам BLAKE3.
defmodule KitsulanWeb.Rpc.ProfileFakeKitsunebi do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  @files %{
    "aa" => {"image/png", 1234},
    "bb" => {"image/gif", 5000},
    "cc" => {"application/zip", 100},
    "dd" => {"image/png", 20 * 1024 * 1024}
  }

  # В этих тестах узел без обмена ключами возвращает URL с паспортом.
  post "/v1/ns/:ns/key" do
    send_resp(conn, 404, "")
  end

  post "/v1/ns/:ns/blob/:hex/:action" do
    Agent.update(:fake_profile_kitsunebi, &[{action, ns, hex} | &1])

    case Map.get(@files, String.slice(hex, 0, 2)) do
      nil ->
        send_resp(conn, 404, "")

      {mime, size} ->
        # Анимации Kitsunebi уменьшенной копии не делает (Р210): у GIF её нет.
        meta =
          if mime == "image/gif",
            do: %{width: 960, height: 540},
            else: %{width: 960, height: 540, preview: String.duplicate("e", 64)}

        body = Jason.encode!(%{size: size, mime: mime, refs: 1, meta: meta})
        conn |> put_resp_content_type("application/json") |> send_resp(200, body)
    end
  end
end

defmodule KitsulanWeb.Rpc.ProfileImageTest do
  @moduledoc """
  Аватар, баннер (30.11, Р22), значок (Р282), картинки сообщества (Р289) и визитка инстанса (Р291):
  паспорт, билет, ссылки в Kitsunebi, размеры, снятие заменённых, гостевые паспорта.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Settings.V1, as: S
  alias Kitsulan.{Janitor, Repo}
  alias KitsulanWeb.GatewayClient, as: Client

  @identity "kitsulan.identity.v1.IdentityService"
  @guilds "kitsulan.guild.v1.GuildService"
  @instance "kitsulan.instance.v1.InstanceService"
  @messages "kitsulan.message.v1.MessageService"
  @png Base.decode16!(String.duplicate("aa", 32), case: :lower)
  @gif Base.decode16!(String.duplicate("bb", 32), case: :lower)
  @zip Base.decode16!(String.duplicate("cc", 32), case: :lower)
  @huge Base.decode16!(String.duplicate("dd", 32), case: :lower)
  @missing Base.decode16!(String.duplicate("00", 32), case: :lower)

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_kitsunebi]

  defp fake_kitsunebi(_ctx) do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_profile_kitsunebi)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.ProfileFakeKitsunebi, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, previous) end)
    :ok
  end

  defp calls, do: Agent.get(:fake_profile_kitsunebi, &Enum.reverse/1)

  defp claims(passport) do
    [_h, p, _s] = String.split(passport, ".")
    Jason.decode!(Base.url_decode64!(p, padding: false))
  end

  defp save_profile(conn, token, fields),
    do:
      call(conn, @identity, "UpdateProfile", struct(Id.UpdateProfileRequest, fields),
        token: token
      )

  defp user_updated(client) do
    {client, %GW.ServerFrame{kind: {:event, %{kind: {:user_updated, event}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_updated, _}}}}, &1),
        2_000
      )

    {client, event}
  end

  defp released do
    Repo.all(from r in "file_releases", select: {r.namespace, r.blake3})
  end

  defp update_local(ctx, fields, token \\ nil) do
    req = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      profile: struct!(G.MemberProfilePatch, fields)
    }

    call(ctx.conn, @guilds, "UpdateMember", req, token: token || ctx.user)
  end

  defp read_local(ctx, guild_id) do
    call(
      ctx.conn,
      @identity,
      "GetUserProfile",
      %Id.GetUserProfileRequest{
        user_id: ctx.user_id,
        guild_id: guild_id
      },
      token: ctx.owner
    )
  end

  describe "профиль сообщества (Р392)" do
    test "отдельные поля, частичная правка и возврат к наследованию", ctx do
      assert {:ok, _} = save_profile(ctx.conn, ctx.user, bio: "Общее")

      assert {:ok, %{member: m}} =
               update_local(ctx,
                 bio: " Здесь ",
                 pronouns: "они",
                 accent_color: 0,
                 avatar_blake3: @png,
                 banner_blake3: @gif
               )

      assert {m.avatar_blake3, m.banner_blake3} == {@png, @gif}
      assert {:ok, %{about: %{bio: "Общее"}, guild_profile: nil}} = read_local(ctx, 0)
      assert {:ok, %{guild_profile: nil}} = read_local(ctx, ctx.guild_id + 9999)
      assert {:ok, %{member: m}} = update_local(ctx, profile_flags: 1)
      assert {m.avatar_blake3, m.banner_blake3, m.profile_flags} == {"", @gif, 1}
      assert released() == [{"kitsulan:instance", @png}]

      assert {:ok, %{guild_profile: %{bio: "Здесь", pronouns: "они", accent_color: 0}}} =
               read_local(ctx, ctx.guild_id)

      assert {:ok, %{member: %{profile_flags: 0}}} =
               update_local(ctx,
                 bio: "",
                 pronouns: "",
                 accent_color: -1,
                 profile_flags: 0,
                 banner_blake3: ""
               )

      assert {:ok, %{guild_profile: %{bio: "", pronouns: "", accent_color: nil}}} =
               read_local(ctx, ctx.guild_id)

      assert {"kitsulan:instance", @gif} in released()
    end

    test "право на ник независимо, даже владелец не меняет чужой профиль", ctx do
      assert {:error, "permission_denied", _, _} =
               update_local(ctx, [avatar_blake3: @png], ctx.owner)

      role = %G.UpdateRoleRequest{
        guild_id: ctx.guild_id,
        role_id: ctx.guild_id,
        permissions: Kitsulan.Guilds.Permissions.mask([:change_nickname])
      }

      assert {:ok, _} = call(ctx.conn, @guilds, "UpdateRole", role, token: ctx.owner)
      assert {:error, "permission_denied", _, _} = update_local(ctx, avatar_blake3: @png)
      assert calls() == []
      nick = %G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, nickname: "Ник"}
      assert {:ok, _} = call(ctx.conn, @guilds, "UpdateMember", nick, token: ctx.user)
      role = %{role | permissions: Kitsulan.Guilds.Permissions.mask([:change_profile])}
      assert {:ok, _} = call(ctx.conn, @guilds, "UpdateRole", role, token: ctx.owner)
      assert {:ok, _} = update_local(ctx, bio: "Описание")

      assert {:error, "permission_denied", _, _} =
               call(ctx.conn, @guilds, "UpdateMember", %{nick | nickname: "Другой"},
                 token: ctx.user
               )
    end

    test "проверка полей", ctx do
      for patch <- [
            [bio: String.duplicate("я", 321)],
            [pronouns: String.duplicate("я", 41)],
            [accent_color: 0x1000000],
            [profile_flags: 4],
            [profile_flags: 1, avatar_blake3: @png]
          ] do
        assert {:error, "invalid_argument", _, _} = update_local(ctx, patch)
      end
    end

    test "после выхода и возврата настройки пусты, бан тоже удаляет профиль", ctx do
      assert {:ok, _} = update_local(ctx, avatar_blake3: @png, profile_flags: 2, bio: "Здесь")

      leave = %G.LeaveGuildRequest{
        guild_id: ctx.guild_id,
        issued_at_ms: System.os_time(:millisecond)
      }

      assert {:ok, _} = call(ctx.conn, @guilds, "LeaveGuild", leave, token: ctx.user)
      assert released() == [{"kitsulan:instance", @png}]

      assert {:ok, %{invite: invite}} =
               call(
                 ctx.conn,
                 @guilds,
                 "CreateInvite",
                 %G.CreateInviteRequest{guild_id: ctx.guild_id},
                 token: ctx.owner
               )

      assert {:ok, _} =
               call(ctx.conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
                 token: ctx.user
               )

      assert {:ok, %{guild_profile: %{bio: "", pronouns: "", accent_color: nil}}} =
               read_local(ctx, ctx.guild_id)

      assert {:ok, %{member: %{avatar_blake3: "", profile_flags: 0}}} =
               update_local(ctx, banner_blake3: @gif)

      assert {:ok, _} =
               call(
                 ctx.conn,
                 @guilds,
                 "BanMember",
                 %G.BanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id},
                 token: ctx.owner
               )

      assert {"kitsulan:instance", @gif} in released()
      assert Kitsulan.Guilds.MemberProfile.fetch(ctx.guild_id, ctx.owner_id, ctx.user_id) == nil
    end

    test "тайм-аут блокирует изменение профиля", ctx do
      req = %G.UpdateMemberRequest{
        guild_id: ctx.guild_id,
        user_id: ctx.user_id,
        timeout_until_ms: System.os_time(:millisecond) + 120_000
      }

      assert {:ok, _} = call(ctx.conn, @guilds, "UpdateMember", req, token: ctx.owner)
      assert {:error, "permission_denied", _, _} = update_local(ctx, bio: "Текст")
    end

    test "исключение освобождает обе ссылки", ctx do
      assert {:ok, _} = update_local(ctx, avatar_blake3: @png, banner_blake3: @gif, bio: "Здесь")
      req = %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}
      assert {:ok, _} = call(ctx.conn, @guilds, "KickMember", req, token: ctx.owner)
      assert Enum.sort(released()) == [{"kitsulan:instance", @png}, {"kitsulan:instance", @gif}]
      assert Kitsulan.Guilds.MemberProfile.fetch(ctx.guild_id, ctx.owner_id, ctx.user_id) == nil
    end
  end

  defp set_icon(conn, token, guild_id, icon) do
    request = %G.UpdateGuildRequest{guild_id: guild_id, icon_blake3: icon}
    call(conn, @guilds, "UpdateGuild", request, token: token)
  end

  defp refs(hash) do
    hex = Base.encode16(hash, case: :lower)
    Enum.count(calls(), &(&1 == {"ref", "kitsulan:instance", hex}))
  end

  test "паспорт загрузки и билет — неймспейс kitsulan:instance, предел 10 МиБ",
       %{conn: conn} = ctx do
    request = fn kind, size ->
      call(
        conn,
        @identity,
        "RequestProfileImageUpload",
        %Id.RequestProfileImageUploadRequest{kind: kind, size_bytes: size},
        token: ctx.user
      )
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "kind"}]}, _} =
             request.(:PROFILE_IMAGE_KIND_UNSPECIFIED, 100)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "size_bytes"}]}, _} =
             request.(:PROFILE_IMAGE_KIND_AVATAR, 10 * 1024 * 1024 + 1)

    {:ok, upload} = request.(:PROFILE_IMAGE_KIND_AVATAR, 2048)
    assert String.ends_with?(upload.upload_url, "/v1/ns/kitsulan:instance/blob")

    assert %{"namespace" => "kitsulan:instance", "action" => "cas:upload", "max_bytes" => 2048} =
             claims(upload.passport)

    # Читать — любому человеку инстанса, весь неймспейс.
    {:ok, ticket} =
      call(conn, @identity, "GetProfileImagesTicket", %Id.GetProfileImagesTicketRequest{},
        token: ctx.owner
      )

    assert String.ends_with?(ticket.ticket.blob_url, "/v1/ns/kitsulan:instance/blob")

    assert %{"namespace" => "kitsulan:instance", "action" => "cas:download", "resource" => "*"} =
             claims(ticket.ticket.passport)

    # И сразу в `Synced` — до первой отрисовки людей у клиента.
    {_client, synced, _hello} = sync(ctx.port, ctx.user)
    assert synced.profile_images.blob_url == ticket.ticket.blob_url
  end

  test "аватар и баннер: ссылка на новую, проверка картинки, заменённая — в очередь снятия",
       %{conn: conn, port: port} = ctx do
    {phone, _, _} = sync(port, ctx.user)

    {:ok, %{user: user}} = save_profile(conn, ctx.user, avatar_blake3: @png)
    assert user.avatar_blake3 == @png
    assert {"ref", "kitsulan:instance", String.duplicate("aa", 32)} in calls()
    {_phone, seen} = user_updated(phone)
    assert seen.user.avatar_blake3 == @png

    {:ok, %{user: user}} = save_profile(conn, ctx.user, banner_blake3: @gif)
    assert {user.avatar_blake3, user.banner_blake3} == {@png, @gif}

    # Не картинка и слишком большая — отказ у поля, ссылка снята; аватар прежний.
    for bad <- [@zip, @huge] do
      assert {:error, "invalid_argument", %{field_violations: [%{field: "avatar_blake3"}]}, _} =
               save_profile(conn, ctx.user, avatar_blake3: bad)

      hex = Base.encode16(bad, case: :lower)
      assert {"unref", "kitsulan:instance", hex} in calls()
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "avatar_blake3"}]}, _} =
             save_profile(conn, ctx.user, avatar_blake3: @missing)

    assert {:error, "invalid_argument", _, _} =
             save_profile(conn, ctx.user, avatar_blake3: "короткий")

    assert released() == []

    # Убрать аватар — его файл в очередь снятия ссылок; баннер на месте.
    {:ok, %{user: user}} = save_profile(conn, ctx.user, avatar_blake3: "")
    assert {user.avatar_blake3, user.banner_blake3} == {"", @gif}
    assert released() == [{"kitsulan:instance", @png}]
  end

  test "имя занято — запись не прошла, ссылка на новую картинку снята", %{conn: conn} = ctx do
    assert {:error, "already_exists", _, _} =
             save_profile(conn, ctx.user, username: "owner", avatar_blake3: @png)

    assert released() == [{"kitsulan:instance", @png}]
  end

  describe "значок сообщества (Р282)" do
    test "паспорт — с правом manage_guild, до загрузки; 0 — новое сообщество",
         %{conn: conn} = ctx do
      request = fn token, kind, guild_id ->
        call(
          conn,
          @identity,
          "RequestProfileImageUpload",
          %Id.RequestProfileImageUploadRequest{kind: kind, size_bytes: 2048, guild_id: guild_id},
          token: token
        )
      end

      assert {:ok, _} = request.(ctx.owner, :PROFILE_IMAGE_KIND_GUILD_ICON, ctx.guild_id)

      assert {:error, "permission_denied", _, _} =
               request.(ctx.user, :PROFILE_IMAGE_KIND_GUILD_ICON, ctx.guild_id)

      assert {:error, "not_found", _, _} =
               request.(ctx.owner, :PROFILE_IMAGE_KIND_GUILD_ICON, 424_242)

      assert {:ok, _} = request.(ctx.user, :PROFILE_IMAGE_KIND_GUILD_ICON, 0)

      assert {:error, "invalid_argument", %{field_violations: [%{field: "guild_id"}]}, _} =
               request.(ctx.owner, :PROFILE_IMAGE_KIND_AVATAR, ctx.guild_id)
    end

    test "смена: ссылка на новый, проверка, заменённый и лишний — в очередь снятия",
         %{conn: conn} = ctx do
      {:ok, %{guild: guild}} = set_icon(conn, ctx.owner, ctx.guild_id, @png)
      assert guild.icon_blake3 == @png
      assert refs(@png) == 1

      # Тот же значок ещё раз: ссылку поставили снова — лишняя уходит в очередь.
      {:ok, %{guild: guild}} = set_icon(conn, ctx.owner, ctx.guild_id, @png)
      assert guild.icon_blake3 == @png
      assert refs(@png) == 2
      assert released() == [{"kitsulan:instance", @png}]

      {:ok, %{guild: guild}} = set_icon(conn, ctx.owner, ctx.guild_id, @gif)
      assert guild.icon_blake3 == @gif
      assert Enum.count(released(), &(&1 == {"kitsulan:instance", @png})) == 2

      # Не картинка — отказ у поля, ссылка снята сразу; значок прежний.
      assert {:error, "invalid_argument", %{field_violations: [%{field: "icon_blake3"}]}, _} =
               set_icon(conn, ctx.owner, ctx.guild_id, @zip)

      assert {"unref", "kitsulan:instance", String.duplicate("cc", 32)} in calls()

      assert {:error, "invalid_argument", %{field_violations: [%{field: "icon_blake3"}]}, _} =
               set_icon(conn, ctx.owner, ctx.guild_id, "короткий")

      # Без права: ссылку успели поставить — снимается.
      assert {:error, "permission_denied", _, _} = set_icon(conn, ctx.user, ctx.guild_id, @png)
      assert Enum.count(released(), &(&1 == {"kitsulan:instance", @png})) == 3

      {:ok, %{guild: guild}} = set_icon(conn, ctx.owner, ctx.guild_id, "")
      assert guild.icon_blake3 == ""
      assert {"kitsulan:instance", @gif} in released()
    end

    test "новое сообщество со значком; уборка удалённого отпускает значок", %{conn: conn} = ctx do
      create = fn icon ->
        call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Нора", icon_blake3: icon},
          token: ctx.user
        )
      end

      assert {:error, "invalid_argument", %{field_violations: [%{field: "icon_blake3"}]}, _} =
               create.(@zip)

      {:ok, %{guild: guild}} = create.(@gif)
      assert guild.icon_blake3 == @gif
      assert refs(@gif) == 1

      {:ok, _} =
        call(conn, @guilds, "DeleteGuild", %G.DeleteGuildRequest{guild_id: guild.guild_id},
          token: ctx.user
        )

      assert released() == []
      assert %{deleted_guilds: 1} = Janitor.purge_deleted()
      assert released() == [{"kitsulan:instance", @gif}]
    end
  end

  describe "баннер, заставка и фон карточки сообщества (Р289)" do
    defp update_guild(conn, ctx, token, fields) do
      request = struct(G.UpdateGuildRequest, Map.put(fields, :guild_id, ctx.guild_id))
      call(conn, @guilds, "UpdateGuild", request, token: token)
    end

    test "картинки с размерами, отдельный баннер и выравнивание; замена и снятие отпускают",
         %{conn: conn} = ctx do
      {:ok, %{guild: g}} =
        update_guild(conn, ctx, ctx.owner, %{
          banner_blake3: @png,
          splash_blake3: @gif,
          embed_splash_blake3: @png,
          detached_banner: true,
          splash_card_alignment: :SPLASH_CARD_ALIGNMENT_LEFT
        })

      assert {g.banner_blake3, g.banner_width, g.banner_height} == {@png, 960, 540}
      assert {g.splash_blake3, g.embed_splash_blake3} == {@gif, @png}
      assert {g.detached_banner, g.splash_card_alignment} == {true, :SPLASH_CARD_ALIGNMENT_LEFT}

      # Не картинка — отказ у своего поля, прежний баннер на месте.
      assert {:error, "invalid_argument", %{field_violations: [%{field: "banner_blake3"}]}, _} =
               update_guild(conn, ctx, ctx.owner, %{banner_blake3: @zip})

      # Заменить баннер, убрать заставку.
      {:ok, %{guild: g}} =
        update_guild(conn, ctx, ctx.owner, %{banner_blake3: @gif, splash_blake3: ""})

      assert {g.banner_blake3, g.splash_blake3, g.splash_width} == {@gif, "", 0}

      assert Enum.sort(released()) ==
               Enum.sort([{"kitsulan:instance", @png}, {"kitsulan:instance", @gif}])

      # Без права — ни паспорта, ни записи.
      upload = %Id.RequestProfileImageUploadRequest{
        kind: :PROFILE_IMAGE_KIND_GUILD_BANNER,
        size_bytes: 100,
        guild_id: ctx.guild_id
      }

      assert {:error, "permission_denied", _, _} =
               call(conn, @identity, "RequestProfileImageUpload", upload, token: ctx.user)

      assert {:error, "permission_denied", _, _} =
               update_guild(conn, ctx, ctx.user, %{splash_blake3: @png})
    end

    test "приглашение до входа: значок и заставка с паспортом на один файл",
         %{conn: conn} = ctx do
      {:ok, _} = update_guild(conn, ctx, ctx.owner, %{icon_blake3: @png, splash_blake3: @gif})

      {:ok, %{invite: invite}} =
        call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
          token: ctx.owner
        )

      {:ok, response} =
        call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: invite.code})

      assert Enum.map(response.public_images, & &1.blake3) == [@png, @gif]

      for image <- response.public_images do
        [_, passport] = String.split(image.url, "?passport=")
        hex = Base.encode16(image.blake3, case: :lower)
        assert String.contains?(image.url, "/v1/ns/kitsulan:instance/blob/#{hex}")

        assert %{"action" => "cas:download", "resource" => "blake3:" <> ^hex} = claims(passport)
      end
    end
  end

  describe "значок и фон экрана входа (Р291)" do
    defp update_instance(conn, token, fields) do
      request = struct(Inst.UpdateInstanceSettingsRequest, fields)
      call(conn, @instance, "UpdateInstanceSettings", request, token: token)
    end

    test "только администратору: паспорт до загрузки и запись; замена и снятие отпускают",
         %{conn: conn} = ctx do
      upload = fn kind, token ->
        request = %Id.RequestProfileImageUploadRequest{kind: kind, size_bytes: 100}
        call(conn, @identity, "RequestProfileImageUpload", request, token: token)
      end

      assert {:error, "permission_denied", _, _} =
               upload.(:PROFILE_IMAGE_KIND_INSTANCE_ICON, ctx.user)

      assert {:ok, _} = upload.(:PROFILE_IMAGE_KIND_INSTANCE_BACKGROUND, ctx.owner)

      assert {:error, "permission_denied", _, _} =
               update_instance(conn, ctx.user, %{icon_blake3: @png})

      {:ok, %{instance: info}} =
        update_instance(conn, ctx.owner, %{icon_blake3: @png, background_blake3: @gif})

      assert {info.icon_blake3, info.background_blake3} == {@png, @gif}

      # Не картинка — отказ у своего поля, прежний значок на месте.
      assert {:error, "invalid_argument", %{field_violations: [%{field: "icon_blake3"}]}, _} =
               update_instance(conn, ctx.owner, %{icon_blake3: @zip})

      # Заменить значок, убрать фон; в журнале инстанса — hex.
      {:ok, %{instance: info}} =
        update_instance(conn, ctx.owner, %{icon_blake3: @gif, background_blake3: ""})

      assert {info.icon_blake3, info.background_blake3} == {@gif, ""}

      assert Enum.sort(released()) ==
               Enum.sort([{"kitsulan:instance", @png}, {"kitsulan:instance", @gif}])

      [changes | _] =
        Repo.all(
          from a in "audit_log",
            where: a.kind == "instance.settings",
            order_by: [desc: a.id],
            select: a.changes
        )

      assert changes["icon_blake3"] ==
               [Base.encode16(@png, case: :lower), Base.encode16(@gif, case: :lower)]
    end

    test "до входа GetInstanceInfo отдаёт значок и фон с паспортом на один файл",
         %{conn: conn} = ctx do
      {:ok, response} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      assert response.public_images == []

      {:ok, _} = update_instance(conn, ctx.owner, %{icon_blake3: @png, background_blake3: @gif})

      {:ok, response} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      assert {response.instance.icon_blake3, response.instance.background_blake3} == {@png, @gif}
      assert Enum.map(response.public_images, & &1.blake3) == [@png, @gif]

      for image <- response.public_images do
        [_, passport] = String.split(image.url, "?passport=")
        hex = Base.encode16(image.blake3, case: :lower)
        assert String.contains?(image.url, "/v1/ns/kitsulan:instance/blob/#{hex}")
        assert %{"action" => "cas:download", "resource" => "blake3:" <> ^hex} = claims(passport)
      end
    end
  end

  describe "свои эмодзи (Р292)" do
    defp create_emojis(conn, token, guild_id, emojis) do
      request = %G.CreateGuildEmojisRequest{
        guild_id: guild_id,
        emojis: for({name, hash} <- emojis, do: %G.NewGuildEmoji{name: name, blake3: hash})
      }

      call(conn, @guilds, "CreateGuildEmojis", request, token: token)
    end

    defp emoji_event(client) do
      {client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_emojis_updated, event}}}}} =
        Client.recv_until(
          client,
          &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_emojis_updated, _}}}}, &1),
          2_000
        )

      {client, event}
    end

    defp react(conn, token, message, emoji, method \\ "AddReaction") do
      request =
        struct(
          if(method == "AddReaction", do: M.AddReactionRequest, else: M.RemoveReactionRequest),
          channel_id: message.channel_id,
          message_id: message.message_id,
          emoji: emoji
        )

      call(conn, @messages, method, request, token: token)
    end

    test "паспорт и пачка — с правом manage_expressions; анимация по Kitsunebi; событие всем",
         %{conn: conn} = ctx do
      upload = fn token, size ->
        request = %Id.RequestProfileImageUploadRequest{
          kind: :PROFILE_IMAGE_KIND_GUILD_EMOJI,
          size_bytes: size,
          guild_id: ctx.guild_id
        }

        call(conn, @identity, "RequestProfileImageUpload", request, token: token)
      end

      assert {:error, "permission_denied", _, _} = upload.(ctx.user, 100)

      assert {:error, "invalid_argument", %{field_violations: [%{field: "size_bytes"}]}, _} =
               upload.(ctx.owner, 600 * 1024)

      assert {:ok, _} = upload.(ctx.owner, 100)

      {client, _synced, _hello} = sync(ctx.port, ctx.user)

      {:ok, response} =
        create_emojis(conn, ctx.owner, ctx.guild_id, [
          {"fox", @png},
          {"fox_dance", @gif},
          {"x", @png},
          {"big", @huge},
          {"fox", @png}
        ])

      assert Enum.map(response.created, &{&1.name, &1.animated, &1.creator_id}) ==
               [{"fox", false, ctx.owner_id}, {"fox_dance", true, ctx.owner_id}]

      assert Enum.map(response.failed, & &1.name) == ["x", "big", "fox"]

      # Повтор имени отпустил свою ссылку той же транзакцией.
      assert released() == [{"kitsulan:instance", @png}]

      {_client, event} = emoji_event(client)

      assert {event.guild_id, Enum.map(event.emojis, & &1.name)} ==
               {ctx.guild_id, ["fox", "fox_dance"]}

      [fox, dance] = response.created

      assert {:error, "permission_denied", _, _} =
               call(
                 conn,
                 @guilds,
                 "UpdateGuildEmoji",
                 %G.UpdateGuildEmojiRequest{
                   guild_id: ctx.guild_id,
                   emoji_id: fox.emoji_id,
                   name: "lis"
                 },
                 token: ctx.user
               )

      assert {:error, "invalid_argument", _, _} =
               call(
                 conn,
                 @guilds,
                 "UpdateGuildEmoji",
                 %G.UpdateGuildEmojiRequest{
                   guild_id: ctx.guild_id,
                   emoji_id: fox.emoji_id,
                   name: "fox_dance"
                 },
                 token: ctx.owner
               )

      assert {:ok, %{emoji: %{name: "lis"}}} =
               call(
                 conn,
                 @guilds,
                 "UpdateGuildEmoji",
                 %G.UpdateGuildEmojiRequest{
                   guild_id: ctx.guild_id,
                   emoji_id: fox.emoji_id,
                   name: "lis"
                 },
                 token: ctx.owner
               )

      assert {:ok, _} =
               call(
                 conn,
                 @guilds,
                 "DeleteGuildEmoji",
                 %G.DeleteGuildEmojiRequest{guild_id: ctx.guild_id, emoji_id: dance.emoji_id},
                 token: ctx.owner
               )

      assert {"kitsulan:instance", @gif} in released()

      # Новая сессия получает эмодзи в структуре сообщества.
      {_client, synced, _hello} = sync(ctx.port, ctx.user)
      [guild] = Enum.filter(synced.guilds, &(&1.guild_id == ctx.guild_id))
      assert Enum.map(guild.structure.emojis, & &1.name) == ["lis"]
    end

    test "картинка по id: переадресация с паспортом на один файл; нет эмодзи — 404",
         %{conn: conn} = ctx do
      {:ok, %{created: [fox]}} = create_emojis(conn, ctx.owner, ctx.guild_id, [{"fox", @png}])

      redirect = get(build_conn(), "/emojis/#{fox.emoji_id}.webp?size=48&animated=true")
      assert redirect.status == 302
      [location] = get_resp_header(redirect, "location")
      hex = Base.encode16(@png, case: :lower)
      assert location =~ "/v1/ns/kitsulan:instance/blob/#{hex}?passport="
      assert String.ends_with?(location, "&width=48&height=48")

      # Без движения — неподвижный первый кадр анимации (Р292).
      still = get(build_conn(), "/emojis/#{fox.emoji_id}.webp?size=48")
      [still_location] = get_resp_header(still, "location")
      assert String.ends_with?(still_location, "&width=48&height=48&still=1")
      [_, passport] = Regex.run(~r/passport=([^&]+)/, location)
      assert %{"resource" => "blake3:" <> ^hex, "action" => "cas:download"} = claims(passport)

      assert get(build_conn(), "/emojis/123.webp").status == 404
      assert get(build_conn(), "/emojis/abc.webp").status == 404
    end

    test "текст и реакции: свой эмодзи — участнику его сообщества, чужой — :name:",
         %{conn: conn} = ctx do
      {:ok, %{created: [fox]}} = create_emojis(conn, ctx.owner, ctx.guild_id, [{"fox", @gif}])

      # Чужое сообщество — его эмодзи лисе недоступен.
      {:ok, %{guild: other}} =
        call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Чужое"}, token: ctx.owner)

      {:ok, %{created: [owl]}} = create_emojis(conn, ctx.owner, other.guild_id, [{"owl", @png}])

      %{message: message} =
        say(
          conn,
          ctx.user,
          ctx.public,
          "привет <:old:#{fox.emoji_id}> <:owl:#{owl.emoji_id}> <:ghost:1>"
        )

      assert message.content == "привет <a:fox:#{fox.emoji_id}> :owl: :ghost:"

      assert {:ok, %{pts: pts}} = react(conn, ctx.user, message, "<:fox:#{fox.emoji_id}>")
      assert pts > 0

      assert {:error, "invalid_argument", _, _} =
               react(conn, ctx.user, message, "<:owl:#{owl.emoji_id}>")

      # Переименовали — та же реакция: ключ остаётся прежним.
      {:ok, _} =
        call(
          conn,
          @guilds,
          "UpdateGuildEmoji",
          %G.UpdateGuildEmojiRequest{guild_id: ctx.guild_id, emoji_id: fox.emoji_id, name: "lis"},
          token: ctx.owner
        )

      assert {:ok, _} = react(conn, ctx.owner, message, "<:lis:#{fox.emoji_id}>")

      {:ok, %{messages: [stored]}} =
        call(
          conn,
          @messages,
          "GetHistory",
          %M.GetHistoryRequest{channel_id: ctx.public, limit: 1},
          token: ctx.owner
        )

      assert Enum.map(stored.reactions, &{&1.emoji, &1.count}) ==
               [{"<a:fox:#{fox.emoji_id}>", 2}]

      # Кто поставил (Р294) — тоже по id, под любым именем.
      {:ok, %{users: users}} =
        call(
          conn,
          @messages,
          "GetReactionUsers",
          %M.GetReactionUsersRequest{
            channel_id: ctx.public,
            message_id: message.message_id,
            emoji: "<:lis:#{fox.emoji_id}>"
          },
          token: ctx.user
        )

      assert Enum.sort(Enum.map(users, & &1.user_id)) == Enum.sort([ctx.owner_id, ctx.user_id])

      # Снять можно по id, как бы ни звался эмодзи.
      assert {:ok, %{pts: removed}} =
               react(conn, ctx.user, message, "<:whatever:#{fox.emoji_id}>", "RemoveReaction")

      assert removed > 0
    end
  end

  describe "копирование выражений между сообществами" do
    setup %{conn: conn} = ctx do
      {:ok, %{guild: source}} =
        call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Источник"},
          token: ctx.user
        )

      refute source.allow_emoji_cloning or source.allow_sticker_cloning

      {:ok, %{created: [emoji]}} =
        create_emojis(conn, ctx.user, source.guild_id, [{String.duplicate("x", 32), @gif}])

      {:ok, %{sticker: sticker}} =
        create_sticker(conn, ctx.user, source.guild_id, %{
          name: "лиса",
          blake3: @png,
          description: "рыжая",
          tags: ["fox", "🦊"]
        })

      {:ok, source: source.guild_id, emoji: emoji, sticker: sticker}
    end

    defp allow_clone(conn, ctx, attrs) do
      request = struct(%G.UpdateGuildRequest{guild_id: ctx.source}, attrs)
      call(conn, @guilds, "UpdateGuild", request, token: ctx.user)
    end

    defp copy_emoji(conn, ctx) do
      request = %G.CloneGuildEmojiRequest{
        guild_id: ctx.guild_id,
        source_emoji_id: ctx.emoji.emoji_id
      }

      call(conn, @guilds, "CloneGuildEmoji", request, token: ctx.owner)
    end

    defp copy_sticker(conn, ctx) do
      request = %G.CloneGuildStickerRequest{
        guild_id: ctx.guild_id,
        source_sticker_id: ctx.sticker.sticker_id
      }

      call(conn, @guilds, "CloneGuildSticker", request, token: ctx.owner)
    end

    test "метаданные по id, карточка только участнику, разрешения раздельны",
         %{conn: conn} = ctx do
      expression = {:emoji_id, ctx.emoji.emoji_id}
      meta = %G.GetExpressionMetadataRequest{expression: expression}
      source = %G.GetExpressionSourceRequest{expression: expression}

      assert {:ok, %{allow_cloning: false, animated: true}} =
               call(conn, @guilds, "GetExpressionMetadata", meta, token: ctx.owner)

      assert {:error, "not_found", _, _} =
               call(conn, @guilds, "GetExpressionSource", source, token: ctx.owner)

      assert {:ok, %{guild: guild}} =
               call(conn, @guilds, "GetExpressionSource", source, token: ctx.user)

      assert guild.guild_id == ctx.source
      assert {:error, "permission_denied", _, _} = copy_emoji(conn, ctx)
      assert {:error, "permission_denied", _, _} = copy_sticker(conn, ctx)
      {:ok, _} = allow_clone(conn, ctx, allow_emoji_cloning: true)

      assert {:ok, %{allow_cloning: true}} =
               call(conn, @guilds, "GetExpressionMetadata", meta, token: ctx.owner)

      assert {:error, "permission_denied", _, _} = copy_sticker(conn, ctx)
      assert {:error, "permission_denied", _, _} = copy_emoji(conn, %{ctx | owner: ctx.user})

      assert {:error, "invalid_argument", _, _} =
               copy_emoji(conn, %{ctx | owner: ctx.user, guild_id: ctx.source})

      assert refs(@png) == 1 and refs(@gif) == 1

      {:ok, %{entries: [entry | _]}} =
        call(conn, @guilds, "ListAuditLog", %G.ListAuditLogRequest{guild_id: ctx.source},
          token: ctx.user
        )

      assert Enum.any?(
               entry.changes,
               &(&1.key == "allow_emoji_cloning" and &1.new_json == "true")
             )
    end

    test "своё имя, автор, ссылка на файл и событие, удаление оригинала не трогает копию",
         %{conn: conn} = ctx do
      {:ok, _} = allow_clone(conn, ctx, allow_emoji_cloning: true)
      {client, _, _} = sync(ctx.port, ctx.user)
      {:ok, %{emoji: first}} = copy_emoji(conn, ctx)
      {_, event} = emoji_event(client)
      assert event.emojis == [first]
      assert first.emoji_id != ctx.emoji.emoji_id

      assert {first.name, first.blake3, first.animated, first.creator_id} ==
               {ctx.emoji.name, @gif, true, ctx.owner_id}

      for suffix <- ["_2", "_3"] do
        {:ok, %{emoji: copy}} = copy_emoji(conn, ctx)
        assert copy.name == String.duplicate("x", 30) <> suffix
      end

      assert refs(@gif) == 4
      delete = %G.DeleteGuildEmojiRequest{guild_id: ctx.source, emoji_id: ctx.emoji.emoji_id}
      {:ok, _} = call(conn, @guilds, "DeleteGuildEmoji", delete, token: ctx.user)
      assert released() == [{"kitsulan:instance", @gif}]
      assert {:error, "not_found", _, _} = copy_emoji(conn, ctx)
      assert Kitsulan.Guilds.Emojis.image(first.emoji_id) == @gif
    end

    test "общий предел эмодзи и стикеров срабатывает до получения ссылки", %{conn: conn} = ctx do
      {:ok, _} = allow_clone(conn, ctx, allow_emoji_cloning: true, allow_sticker_cloning: true)

      # Два последовательных окна допускают максимум 20 копий, даже если тест попал на границу.
      attempts =
        Enum.reduce_while(1..21, 0, fn i, count ->
          result = if rem(i, 2) == 1, do: copy_emoji(conn, ctx), else: copy_sticker(conn, ctx)

          case result do
            {:ok, _} -> {:cont, count + 1}
            {:error, "resource_exhausted", %{retry_after_ms: ms}, _} when ms > 0 -> {:halt, count}
          end
        end)

      assert attempts in 10..20
      assert refs(@png) + refs(@gif) == attempts + 2
    end

    test "стикер сохраняет теги и описание, выключение запрещает следующую копию",
         %{conn: conn} = ctx do
      {:ok, _} = allow_clone(conn, ctx, allow_sticker_cloning: true)
      {:ok, %{sticker: first}} = copy_sticker(conn, ctx)
      {:ok, %{sticker: second}} = copy_sticker(conn, ctx)
      assert {first.name, second.name} == {"лиса", "лиса_2"}

      assert {first.blake3, first.tags, first.description, first.creator_id} ==
               {@png, ctx.sticker.tags, ctx.sticker.description, ctx.owner_id}

      {:ok, _} = allow_clone(conn, ctx, allow_sticker_cloning: false)
      assert {:error, "permission_denied", _, _} = copy_sticker(conn, ctx)
      assert refs(@png) == 3
    end
  end

  describe "стикеры (Р292)" do
    defp create_sticker(conn, token, guild_id, fields) do
      request = struct(G.CreateGuildStickerRequest, Map.put(fields, :guild_id, guild_id))
      call(conn, @guilds, "CreateGuildSticker", request, token: token)
    end

    test "добавить, поправить, удалить — с правом manage_expressions; событие всем",
         %{conn: conn} = ctx do
      passport = %Id.RequestProfileImageUploadRequest{
        kind: :PROFILE_IMAGE_KIND_GUILD_STICKER,
        size_bytes: 100,
        guild_id: ctx.guild_id
      }

      assert {:error, "permission_denied", _, _} =
               call(conn, @identity, "RequestProfileImageUpload", passport, token: ctx.user)

      assert {:error, "permission_denied", _, _} =
               create_sticker(conn, ctx.user, ctx.guild_id, %{name: "лис", blake3: @png})

      assert {:error, "invalid_argument", %{field_violations: [%{field: "name"}]}, _} =
               create_sticker(conn, ctx.owner, ctx.guild_id, %{name: "x", blake3: @png})

      {client, _synced, _hello} = sync(ctx.port, ctx.user)

      {:ok, %{sticker: sticker}} =
        create_sticker(conn, ctx.owner, ctx.guild_id, %{
          name: " лис ",
          description: "рыжий",
          tags: ["🦊", "fox", "fox"],
          blake3: @gif
        })

      assert {sticker.name, sticker.description, sticker.tags, sticker.animated} ==
               {"лис", "рыжий", ["🦊", "fox"], true}

      {_client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_stickers_updated, event}}}}} =
        Client.recv_until(
          client,
          &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_stickers_updated, _}}}}, &1),
          2_000
        )

      assert Enum.map(event.stickers, & &1.name) == ["лис"]

      {:ok, %{sticker: updated}} =
        call(
          conn,
          @guilds,
          "UpdateGuildSticker",
          %G.UpdateGuildStickerRequest{
            guild_id: ctx.guild_id,
            sticker_id: sticker.sticker_id,
            name: "лисица",
            replace_tags: true,
            tags: []
          },
          token: ctx.owner
        )

      assert {updated.name, updated.description, updated.tags} == {"лисица", "рыжий", []}

      {:ok, _} =
        call(
          conn,
          @guilds,
          "DeleteGuildSticker",
          %G.DeleteGuildStickerRequest{guild_id: ctx.guild_id, sticker_id: sticker.sticker_id},
          token: ctx.owner
        )

      assert {"kitsulan:instance", @gif} in released()
    end

    test "в сообщении — до трёх своих стикеров, текст не обязателен; картинка по id",
         %{conn: conn} = ctx do
      {:ok, %{sticker: fox}} =
        create_sticker(conn, ctx.owner, ctx.guild_id, %{name: "лис", blake3: @png})

      {:ok, %{guild: other}} =
        call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Чужое"}, token: ctx.owner)

      {:ok, %{sticker: owl}} =
        create_sticker(conn, ctx.owner, other.guild_id, %{name: "сова", blake3: @png})

      send = fn token, ids ->
        request = %M.SendMessageRequest{channel_id: ctx.public, content: "", sticker_ids: ids}
        call(conn, @messages, "SendMessage", request, token: token)
      end

      {:ok, %{message: message}} = send.(ctx.user, [fox.sticker_id])

      assert Enum.map(message.stickers, &{&1.sticker_id, &1.name, &1.animated}) ==
               [{fox.sticker_id, "лис", false}]

      assert {:error, "invalid_argument", %{field_violations: [%{field: "sticker_ids"}]}, _} =
               send.(ctx.user, [owl.sticker_id])

      assert {:error, "invalid_argument", _, _} =
               send.(ctx.owner, [fox.sticker_id, owl.sticker_id, 1, 2])

      redirect = get(build_conn(), "/stickers/#{fox.sticker_id}.webp?size=320")
      assert redirect.status == 302
      [location] = get_resp_header(redirect, "location")
      assert location =~ "/blob/#{Base.encode16(@png, case: :lower)}?passport="
      assert get(build_conn(), "/stickers/1.webp").status == 404
    end
  end

  describe "значок роли (Р292)" do
    defp update_role(conn, ctx, role_id, fields) do
      request =
        struct(
          G.UpdateRoleRequest,
          Map.merge(fields, %{guild_id: ctx.guild_id, role_id: role_id})
        )

      call(conn, @guilds, "UpdateRole", request, token: ctx.owner)
    end

    test "картинка без анимации или Unicode-эмодзи — одно из двух; замена и удаление отпускают",
         %{conn: conn} = ctx do
      passport = fn token, size ->
        request = %Id.RequestProfileImageUploadRequest{
          kind: :PROFILE_IMAGE_KIND_GUILD_ROLE_ICON,
          size_bytes: size,
          guild_id: ctx.guild_id
        }

        call(conn, @identity, "RequestProfileImageUpload", request, token: token)
      end

      assert {:error, "permission_denied", _, _} = passport.(ctx.user, 100)
      assert {:error, "invalid_argument", _, _} = passport.(ctx.owner, 300 * 1024)
      assert {:ok, _} = passport.(ctx.owner, 100)

      {:ok, %{role: role}} =
        call(
          conn,
          @guilds,
          "CreateRole",
          %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Лисы"},
          token: ctx.owner
        )

      {:ok, %{role: with_icon}} = update_role(conn, ctx, role.role_id, %{icon_blake3: @png})
      assert {with_icon.icon_blake3, with_icon.unicode_emoji} == {@png, ""}

      # Анимация — отказ у поля, её ссылка снята; прежний значок на месте.
      assert {:error, "invalid_argument", %{field_violations: [%{field: "icon_blake3"}]}, _} =
               update_role(conn, ctx, role.role_id, %{icon_blake3: @gif})

      assert {"kitsulan:instance", @gif} in released()

      assert {:error, "invalid_argument", %{field_violations: [%{field: "unicode_emoji"}]}, _} =
               update_role(conn, ctx, role.role_id, %{unicode_emoji: "лиса"})

      {:ok, %{role: with_emoji}} = update_role(conn, ctx, role.role_id, %{unicode_emoji: "🦊"})
      assert {with_emoji.icon_blake3, with_emoji.unicode_emoji} == {"", "🦊"}
      assert {"kitsulan:instance", @png} in released()

      {:ok, %{role: _}} = update_role(conn, ctx, role.role_id, %{icon_blake3: @png})

      {:ok, _} =
        call(
          conn,
          @guilds,
          "DeleteRole",
          %G.DeleteRoleRequest{guild_id: ctx.guild_id, role_id: role.role_id},
          token: ctx.owner
        )

      assert Enum.count(released(), &(&1 == {"kitsulan:instance", @png})) == 2
    end
  end

  test "значок администратора зависит от прав, скрывается отдельно и синхронизируется (Р391)",
       %{conn: conn} = ctx do
    profile = fn ->
      {:ok, response} =
        call(conn, @identity, "GetUserProfile", %Id.GetUserProfileRequest{user_id: ctx.owner_id},
          token: ctx.user
        )

      response.about
    end

    assert %{admin_badge_visible: true, hide_admin_badge: nil} = profile.()
    {phone, synced, _} = sync(ctx.port, ctx.owner)
    refute synced.about.hide_admin_badge

    assert {:ok, %{about: %{admin_badge_visible: false, hide_admin_badge: true}}} =
             save_profile(conn, ctx.owner, hide_admin_badge: true)

    {_, event} = user_updated(phone)
    assert event.about.hide_admin_badge
    assert %{admin_badge_visible: false, hide_admin_badge: nil} = profile.()

    assert {:ok, %{about: %{admin_badge_visible: false, hide_admin_badge: true}}} =
             save_profile(conn, ctx.owner, bio: "Владелец")

    assert {:ok, _} = save_profile(conn, ctx.owner, hide_admin_badge: false)
    assert profile.().admin_badge_visible

    # Видимость не даёт прав, даже если явно включить значок.
    assert {:ok, %{about: %{admin_badge_visible: false}}} =
             save_profile(conn, ctx.user, hide_admin_badge: false)

    Repo.update_all(from(u in Kitsulan.Identity.User, where: u.id == ^ctx.owner_id),
      set: [flags: 0]
    )

    refute profile.().admin_badge_visible
  end

  describe "цвет и местное время (Р390)" do
    test "только собственные сессии получают зону и аудиторию в событии", %{conn: conn} = ctx do
      {phone, _, _} = sync(ctx.port, ctx.user)
      {other, _, _} = sync(ctx.port, ctx.owner)

      {:ok, _} =
        save_profile(conn, ctx.user, %{
          timezone: "Europe/Stockholm",
          timezone_privacy_flags: 6,
          accent_color: 0x8055FF
        })

      {_, own} = user_updated(phone)
      {_, public} = user_updated(other)

      assert %{timezone: "Europe/Stockholm", timezone_privacy_flags: 6, accent_color: 0x8055FF} =
               own.about

      assert public.user.user_id == ctx.user_id
      assert public.about == nil
    end

    test "зона и правила остаются у владельца, смещение зависит от зрителя",
         %{conn: conn} = ctx do
      profile = fn token ->
        {:ok, response} =
          call(conn, @identity, "GetUserProfile", %Id.GetUserProfileRequest{user_id: ctx.user_id},
            token: token
          )

        response
      end

      assert {:ok,
              %{about: %{accent_color: 0, timezone: "Asia/Kathmandu", timezone_privacy_flags: 4}}} =
               save_profile(conn, ctx.user, %{
                 accent_color: 0,
                 timezone: "Asia/Kathmandu",
                 timezone_privacy_flags: 4
               })

      assert %{
               timezone_offset: 345,
               about: %{accent_color: 0, timezone: nil, timezone_privacy_flags: nil}
             } = profile.(ctx.owner)

      assert profile.(ctx.user).about.timezone == "Asia/Kathmandu"
      {_client, synced, _hello} = sync(ctx.port, ctx.user)
      assert synced.about.timezone == "Asia/Kathmandu"
      assert synced.about.timezone_privacy_flags == 4

      assert {:ok, _} = save_profile(conn, ctx.user, %{timezone_privacy_flags: 2})
      assert is_nil(profile.(ctx.owner).timezone_offset)

      for {a, b} <- [{ctx.owner_id, ctx.user_id}, {ctx.user_id, ctx.owner_id}] do
        Kitsulan.Relationships.Friends.change(a, {:user_id, b}, {:request, true})
      end

      assert profile.(ctx.owner).timezone_offset == 345
      assert {:ok, _} = save_profile(conn, ctx.user, %{timezone_privacy_flags: 0})
      assert is_nil(profile.(ctx.owner).timezone_offset)

      assert {:ok, _} =
               save_profile(conn, ctx.user, %{timezone: "UTC", timezone_privacy_flags: 1})

      assert profile.(ctx.owner).timezone_offset == 0

      assert {:ok, _} =
               Kitsulan.Relationships.set_blocked(
                 ctx.user_id,
                 ctx.owner_id,
                 true,
                 System.system_time(:millisecond)
               )

      assert is_nil(profile.(ctx.owner).timezone_offset)

      assert {:ok, %{about: %{accent_color: nil, timezone: nil}}} =
               save_profile(conn, ctx.user, %{accent_color: -1, timezone: ""})

      assert is_nil(profile.(ctx.user).timezone_offset)
    end

    test "проверка полей атомарна, смена сезона учитывается без записи", %{conn: conn} = ctx do
      alias Kitsulan.Identity.ProfileDetails

      assert {:ok, 0} =
               Repo.transaction(fn ->
                 assert is_nil(ProfileDetails.offset_at("Missing/Zone", ~U[2026-01-15 12:00:00Z]))
                 ProfileDetails.offset_at("UTC", ~U[2026-01-15 12:00:00Z])
               end)

      assert ProfileDetails.offset_at("Europe/Stockholm", ~U[2026-01-15 12:00:00Z]) == 60
      assert ProfileDetails.offset_at("Europe/Stockholm", ~U[2026-07-15 12:00:00Z]) == 120
      assert ProfileDetails.offset_at("America/New_York", ~U[2026-01-15 12:00:00Z]) == -300

      for {key, value} <- [
            timezone: "Missing/Zone",
            timezone: "UTC+17",
            timezone_privacy_flags: 8,
            accent_color: 0x1000000,
            accent_color: -2
          ] do
        field = Atom.to_string(key)

        assert {:error, "invalid_argument", %{field_violations: [%{field: ^field}]}, _} =
                 save_profile(conn, ctx.user, %{key => value, bio: "не сохранять"})
      end

      assert {:ok, %{about: %{bio: "", accent_color: 0xFFFFFF, timezone_privacy_flags: 1}}} =
               save_profile(conn, ctx.user, %{accent_color: 0xFFFFFF})
    end
  end

  describe "«о себе» и местоимения (Р293)" do
    test "сохраняются с обрезкой, пусто убирает; видит тот, кто видит человека",
         %{conn: conn} = ctx do
      {:ok, %{user: _}} =
        save_profile(conn, ctx.user, %{
          bio: "  Лиса из норы. Люблю Factorio.  ",
          pronouns: " она "
        })

      profile = fn token, user_id ->
        call(conn, @identity, "GetUserProfile", %Id.GetUserProfileRequest{user_id: user_id},
          token: token
        )
      end

      assert {:ok,
              %{
                about: %{bio: "Лиса из норы. Люблю Factorio.", pronouns: "она"},
                user: %{user_id: id}
              }} = profile.(ctx.owner, ctx.user_id)

      assert id == ctx.user_id

      assert {:error, "invalid_argument", %{field_violations: [%{field: "bio"}]}, _} =
               save_profile(conn, ctx.user, %{bio: String.duplicate("я", 321)})

      assert {:error, "invalid_argument", %{field_violations: [%{field: "pronouns"}]}, _} =
               save_profile(conn, ctx.user, %{pronouns: String.duplicate("я", 41)})

      {:ok, %{about: %{pronouns: ""}}} = save_profile(conn, ctx.user, %{pronouns: ""})

      assert {:ok, %{about: %{pronouns: "", bio: "Лиса из норы. Люблю Factorio."}}} =
               profile.(ctx.user, ctx.user_id)

      # Свои — и в снимке сессии.
      {_client, synced, _hello} = sync(ctx.port, ctx.user)
      assert synced.about.bio == "Лиса из норы. Люблю Factorio."

      # Вышла из общего сообщества — владелец её больше не видит.
      {:ok, _} =
        call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
          token: ctx.user
        )

      assert {:error, "not_found", _, _} = profile.(ctx.owner, ctx.user_id)
    end

    test "статус-текст со своим эмодзи — из сообщества, где состоишь (Р61)",
         %{conn: conn} = ctx do
      {:ok, %{created: [fox]}} = create_emojis(conn, ctx.owner, ctx.guild_id, [{"fox", @gif}])

      set = fn emoji ->
        request = %S.SetUserSettingsRequest{
          custom_status: %S.CustomStatus{text: "в норе", emoji: emoji},
          issued_at_ms: System.os_time(:millisecond)
        }

        call(conn, "kitsulan.settings.v1.SettingsService", "SetUserSettings", request,
          token: ctx.user
        )
      end

      # Имя и анимация — из сообщества, а не от клиента.
      assert {:ok, %{settings: %{custom_status: %{emoji: emoji}}}} =
               set.("<:old_name:#{fox.emoji_id}>")

      assert emoji == "<a:fox:#{fox.emoji_id}>"

      {:ok, _} =
        call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
          token: ctx.user
        )

      assert {:error, "invalid_argument", %{field_violations: [%{field: "custom_status"}]}, _} =
               set.("<a:fox:#{fox.emoji_id}>")
    end
  end

  test "оба баннера только в разрешённом профиле, в общих карточках остаётся аватар", c do
    assert {:ok, _} =
             save_profile(c.conn, c.user,
               avatar_blake3: @png,
               banner_blake3: @gif,
               bio: "Текст",
               pronouns: "они",
               accent_color: 123,
               timezone: "Asia/Kathmandu",
               timezone_privacy_flags: 4
             )

    assert {:ok, _} = update_local(c, banner_blake3: @png, bio: "Местный")

    assert {:ok, %{user: %{banner_blake3: @gif}, guild_profile: %{banner_blake3: @png}}} =
             read_local(c, c.guild_id)

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.settings.v1.SettingsService",
               "SetUserSettings",
               %Kitsulan.Settings.V1.SetUserSettingsRequest{profile_privacy: 2},
               token: c.user
             )

    assert {:ok,
            %{
              user: %{banner_blake3: "", avatar_blake3: @png},
              profile_limited: true,
              about: nil,
              guild_profile: nil,
              connections: [],
              timezone_offset: nil
            }} = read_local(c, c.guild_id)

    assert KitsulanWeb.Rpc.Proto.user(Kitsulan.Repo.get!(Kitsulan.Identity.User, c.user_id)).banner_blake3 ==
             ""

    member =
      Kitsulan.Repo.get_by!(Kitsulan.Guilds.Member, guild_id: c.guild_id, user_id: c.user_id)

    assert KitsulanWeb.Rpc.Proto.member(member).banner_blake3 == ""
  end
end
