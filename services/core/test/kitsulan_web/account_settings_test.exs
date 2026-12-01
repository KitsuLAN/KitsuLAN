defmodule KitsulanWeb.AccountSettingsTest do
  @moduledoc """
  Ш5.2в, часть 1: настройки аккаунта по полям (Р46) — офлайн-действие по
  времени каждого поля (Р23), блок настроек клиента — сравнением версии,
  `Ready`, событие всем сессиям, статус из настроек при `Identify`.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Settings.V1, as: S

  @settings "kitsulan.settings.v1.SettingsService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set(conn, token, fields) do
    request = struct!(S.SetUserSettingsRequest, fields)
    call(conn, @settings, "SetUserSettings", request, token: token)
  end

  defp now, do: System.os_time(:millisecond)

  defp settings_event(client) do
    {client, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:user_settings_updated, e}}}}} =
      next_event(client)

    assert seq > 0
    {client, e.settings}
  end

  test "по полю: старое действие не затирает новое поле, свежее поле рядом применяется",
       %{conn: conn} = ctx do
    at = now() - 10_000

    {:ok, %{applied: true, settings: s}} =
      set(conn, ctx.user, status: :STATUS_CHOICE_DO_NOT_DISTURB, issued_at_ms: at)

    assert s.status == :STATUS_CHOICE_DO_NOT_DISTURB and s.locale == nil
    assert s.updated_at_ms == at

    # Офлайн-действие старше: язык (его ещё не меняли) применяется, статус — нет.
    {:ok, %{applied: false, settings: s}} =
      set(conn, ctx.user, status: :STATUS_CHOICE_ONLINE, locale: "ru", issued_at_ms: at - 5_000)

    assert {s.status, s.locale} == {:STATUS_CHOICE_DO_NOT_DISTURB, "ru"}
    assert s.updated_at_ms == at

    # Одинаковое время — применяется: повтор безвреден.
    {:ok, %{applied: true, settings: s}} =
      set(conn, ctx.user, status: :STATUS_CHOICE_IDLE, issued_at_ms: at)

    assert s.status == :STATUS_CHOICE_IDLE

    # Только старое — ничего не меняется, событие не уходит.
    {:ok, %{applied: false, settings: same}} =
      set(conn, ctx.user, status: :STATUS_CHOICE_ONLINE, issued_at_ms: at - 1)

    assert same == s
  end

  test "все поля туда и обратно, Ready, событие всем сессиям пользователя",
       %{conn: conn, port: port} = ctx do
    {desk, ready, _} = sync(port, ctx.user)
    assert ready.user_settings == %S.UserSettings{}
    {phone, _, _} = sync(port, ctx.user)

    folders = %S.GuildFolderList{
      folders: [
        %S.GuildFolder{
          folder_id: 7,
          name: "Работа",
          color: 0x3366FF,
          icon: "star",
          icon_when_collapsed: true,
          guild_ids: [ctx.guild_id]
        },
        %S.GuildFolder{folder_id: -1, guild_ids: []}
      ]
    }

    fields = [
      status: :STATUS_CHOICE_INVISIBLE,
      status_resets_at_ms: 1_900_000_000_000,
      status_resets_to: :STATUS_CHOICE_ONLINE,
      locale: "ru",
      regional_format: "",
      time_format: :TIME_FORMAT_TWENTY_FOUR_HOUR,
      timestamp_format: :TIMESTAMP_FORMAT_DAY_MONTH_YEAR,
      theme: "coal",
      developer_mode: true,
      message_display_compact: true,
      inline_attachment_media: false,
      inline_embed_media: false,
      render_embeds: false,
      render_reactions: false,
      render_spoilers: :SPOILER_REVEAL_IF_MODERATOR,
      gif_auto_play: false,
      animate_emoji: false,
      animate_stickers: :STICKER_ANIMATION_NEVER,
      default_hide_muted_channels: true,
      afk_timeout_ms: 300_000,
      guild_folders: folders,
      trusted_domains: %S.DomainList{domains: ["example.org", "*"]},
      client_preferences: <<1, 2, 3>>
    ]

    {:ok, %{applied: true, settings: s}} = set(conn, ctx.user, fields ++ [issued_at_ms: now()])

    for {name, value} <- fields, do: assert(Map.fetch!(s, name) == value, "поле #{name}")
    assert s.client_preferences_version == 1

    # Событие — каждой сессии пользователя, и той, что меняла, — с итогом.
    {_desk, seen} = settings_event(desk)
    {_phone, seen_phone} = settings_event(phone)
    assert seen == s and seen_phone == s

    {_tablet, ready, _} = sync(port, ctx.user)
    assert ready.user_settings == s

    # Чужим событие не уходит.
    {owner, _, _} = sync(port, ctx.owner)
    {:ok, _} = set(conn, ctx.user, theme: "light", issued_at_ms: now())

    assert {_owner, :timeout} =
             KitsulanWeb.GatewayClient.recv_until(
               owner,
               &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_settings_updated, _}}}}, &1),
               300
             )
  end

  test "блок настроек клиента: запись сравнением версии, конфликт — с текущими в details",
       %{conn: conn} = ctx do
    {:ok, %{settings: s}} =
      set(conn, ctx.user, client_preferences: "раз", issued_at_ms: now())

    assert {s.client_preferences, s.client_preferences_version} == {"раз", 1}

    {:ok, %{settings: s}} =
      set(conn, ctx.user,
        client_preferences: "два",
        client_preferences_version: 1,
        issued_at_ms: now()
      )

    assert {s.client_preferences, s.client_preferences_version} == {"два", 2}

    # Построено на старой версии: не применено ничего, даже свежее поле рядом.
    assert {:error, "aborted", %{code: :ERROR_CODE_CONFLICT}, error} =
             set(conn, ctx.user,
               client_preferences: "три",
               client_preferences_version: 1,
               theme: "light",
               issued_at_ms: now()
             )

    current = error_detail(error, S.UserSettings)
    assert {current.client_preferences, current.client_preferences_version} == {"два", 2}
    assert current.theme == nil

    # Без блока версия не смотрится; время блок не двигает.
    {:ok, %{applied: true, settings: s}} =
      set(conn, ctx.user, theme: "light", client_preferences_version: 0, issued_at_ms: 1)

    assert {s.theme, s.client_preferences_version} == {"light", 2}

    # Пусто — стереть; версия всё равно растёт.
    {:ok, %{settings: s}} =
      set(conn, ctx.user, client_preferences: "", client_preferences_version: 2, issued_at_ms: 1)

    assert {s.client_preferences, s.client_preferences_version} == {nil, 3}
  end

  test "Identify без статуса — с выбранным в настройках; невидимка для других — не в сети",
       %{conn: conn, port: port} = ctx do
    # Действует статус последней подключившейся сессии (Р21).
    {_desk, _, _} = sync(port, ctx.owner)
    assert Kitsulan.Presence.status(ctx.owner_id) == :online

    {:ok, _} = set(conn, ctx.owner, status: :STATUS_CHOICE_INVISIBLE, issued_at_ms: now())
    {_phone, _, _} = sync(port, ctx.owner)
    assert Kitsulan.Presence.status(ctx.owner_id) == :offline

    # Названный статус сильнее выбранного.
    {_tablet, _, _} = sync(port, ctx.owner, :PRESENCE_STATUS_IDLE)
    assert Kitsulan.Presence.status(ctx.owner_id) == :idle
  end

  describe "статус-текст (Р293)" do
    defp presence(client, timeout \\ 2_000),
      do: next_ephemeral(client, :presence_updated, timeout)

    test "обрезка, Unicode-эмодзи; виден в присутствии и списке по запросу; пустой убирает",
         %{conn: conn, port: port} = ctx do
      {owner, _, _} = sync(port, ctx.owner)
      {_fox, _, _} = sync(port, ctx.user)
      {owner, _online} = presence(owner)

      status = %S.CustomStatus{text: "  чиню трубы  ", emoji: "🦊", expires_at_ms: 0}

      {:ok, %{settings: settings}} =
        set(conn, ctx.user, custom_status: status, issued_at_ms: now())

      assert settings.custom_status == %S.CustomStatus{text: "чиню трубы", emoji: "🦊"}

      {owner, %{presence: p}} = presence(owner)
      assert {p.user_id, p.status} == {ctx.user_id, :PRESENCE_STATUS_ONLINE}
      assert p.custom_status == %S.CustomStatus{text: "чиню трубы", emoji: "🦊"}

      request = %GW.RequestMembers{guild_id: ctx.guild_id, query: "", nonce: 1}
      owner = send_kind(owner, :request_members, request)
      {owner, %{presences: presences}} = next_ephemeral(owner, :members_chunk)

      assert %{custom_status: %{text: "чиню трубы"}} =
               Enum.find(presences, &(&1.user_id == ctx.user_id))

      # Новая сессия знает его сразу — из настроек.
      {_desk, synced, _} = sync(port, ctx.user)
      assert synced.user_settings.custom_status.text == "чиню трубы"

      # Без текста и эмодзи — убран.
      {:ok, %{settings: settings}} =
        set(conn, ctx.user, custom_status: %S.CustomStatus{}, issued_at_ms: now())

      assert settings.custom_status == nil
      {_owner, %{presence: p}} = presence(owner)
      assert {p.user_id, p.custom_status} == {ctx.user_id, nil}
    end

    test "невидимке и погасший не видны; новая сессия не воскрешает старый",
         %{conn: conn, port: port} = ctx do
      {owner, _, _} = sync(port, ctx.owner)

      # Невидимка: статус-текст есть в его настройках, другим — ни кадра.
      {_ghost, _, _} = sync(port, ctx.user, :PRESENCE_STATUS_OFFLINE)
      status = %S.CustomStatus{text: "тут меня нет", expires_at_ms: 0}

      {:ok, %{settings: settings}} =
        set(conn, ctx.user, custom_status: status, issued_at_ms: now())

      assert settings.custom_status.text == "тут меня нет"
      assert {owner, :timeout} = presence(owner, 300)
      assert Kitsulan.Presence.current(ctx.user_id) == {:offline, false, nil}

      # Погасший: в настройках его нет, в присутствии — тоже.
      gone = %S.CustomStatus{text: "на обеде", expires_at_ms: now() - 1_000}
      {:ok, %{settings: settings}} = set(conn, ctx.user, custom_status: gone, issued_at_ms: now())
      assert settings.custom_status == nil

      {_fox, _, _} = sync(port, ctx.user)
      {_owner, %{presence: p}} = presence(owner)
      assert {p.user_id, p.status, p.custom_status} == {ctx.user_id, :PRESENCE_STATUS_ONLINE, nil}
    end

    test "проверка: длина, вид эмодзи, чужой свой эмодзи", %{conn: conn} = ctx do
      long = %S.CustomStatus{text: String.duplicate("я", 129)}

      assert {:error, "failed_precondition",
              %{code: :ERROR_CODE_LIMIT_EXCEEDED, field_violations: [%{field: "custom_status"}]},
              _} = set(conn, ctx.user, custom_status: long, issued_at_ms: now())

      assert {:ok, _} =
               set(conn, ctx.user,
                 custom_status: %S.CustomStatus{text: String.duplicate("я", 128)},
                 issued_at_ms: now()
               )

      for emoji <- ["лиса", ":fox:", "🦊🦊"] do
        assert {:error, "invalid_argument", %{field_violations: [%{field: "custom_status"}]}, _} =
                 set(conn, ctx.user,
                   custom_status: %S.CustomStatus{emoji: emoji},
                   issued_at_ms: now()
                 )
      end

      assert {:error, "invalid_argument", %{field_violations: [%{field: "custom_status"}]}, _} =
               set(conn, ctx.user,
                 custom_status: %S.CustomStatus{emoji: "<:fox:123456789>"},
                 issued_at_ms: now()
               )
    end
  end

  test "проверка: незнакомое значение, пределы", %{conn: conn} = ctx do
    assert {:error, "invalid_argument", %{field_violations: [%{field: "status"}]}, _} =
             set(conn, ctx.user, status: 9, issued_at_ms: now())

    assert {:error, "invalid_argument", %{field_violations: [%{field: "status_resets_at_ms"}]}, _} =
             set(conn, ctx.user, status_resets_at_ms: -1, issued_at_ms: now())

    assert {:error, "failed_precondition",
            %{code: :ERROR_CODE_LIMIT_EXCEEDED, field_violations: [%{field: "locale"}]}, _} =
             set(conn, ctx.user, locale: String.duplicate("a", 65), issued_at_ms: now())

    domains = %S.DomainList{domains: List.duplicate("example.org", 1001)}

    assert {:error, "failed_precondition", %{field_violations: [%{field: "trusted_domains"}]}, _} =
             set(conn, ctx.user, trusted_domains: domains, issued_at_ms: now())

    folder = %S.GuildFolder{folder_id: 1, guild_ids: Enum.to_list(1..201)}

    assert {:error, "failed_precondition", %{field_violations: [%{field: "guild_folders"}]}, _} =
             set(conn, ctx.user,
               guild_folders: %S.GuildFolderList{folders: [folder]},
               issued_at_ms: now()
             )

    assert {:error, "failed_precondition", %{field_violations: [%{field: "client_preferences"}]},
            _} =
             set(conn, ctx.user,
               client_preferences: :binary.copy(<<0>>, 512 * 1024 + 1),
               issued_at_ms: now()
             )

    # Ничего из отвергнутого не записано.
    assert Kitsulan.Settings.user_settings(ctx.user_id).fields == %{}
  end
end
