defmodule KitsulanWeb.Gateway.Wire do
  @moduledoc """
  Доменные события и снимки ядра → кадры шлюза (gateway.v1). Ядро о
  Protobuf не знает: процесс гильдии шлёт сессиям доменные события, кадры из
  них собирает сессия — глазами своего пользователя (`nonce` только автору).
  """

  import Ecto.Query

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.ChannelState
  alias Kitsulan.Repo
  alias KitsulanWeb.Rpc.Proto

  @protocol_version 1

  def protocol_version, do: @protocol_version

  @doc """
  Кадр сервера в байты. Байты по видам кадра (у события — вид события) — в телеметрию
  `[:kitsulan, :gateway, :frame_out]` (Р367, замер трафика). Кадр кодируется раз на сессию, поэтому
  счёт — отправленное: событие без соединения уходит из буфера при `Resume` уже закодированным.
  """
  @spec encode(GW.ServerFrame.t()) :: binary()
  def encode(frame) do
    binary = GW.ServerFrame.encode(frame)

    :telemetry.execute([:kitsulan, :gateway, :frame_out], %{bytes: byte_size(binary)}, %{
      kind: frame_kind(frame)
    })

    binary
  end

  defp frame_kind(%GW.ServerFrame{kind: {:event, %GW.Event{kind: {kind, _}}}}), do: kind
  defp frame_kind(%GW.ServerFrame{kind: {kind, _}}), do: kind
  defp frame_kind(_frame), do: :unknown

  def hello(interval_ms) do
    info = Kitsulan.Instance.info()

    %GW.ServerFrame{
      kind:
        {:hello,
         %GW.Hello{
           min_protocol_version: @protocol_version,
           max_protocol_version: @protocol_version,
           heartbeat_interval_ms: interval_ms,
           instance: Proto.instance_info(info),
           server_time_ms: info.server_time_ms
         }}
    }
  end

  def heartbeat_ack, do: %GW.ServerFrame{kind: {:heartbeat_ack, %GW.HeartbeatAck{}}}
  def resumed, do: %GW.ServerFrame{kind: {:resumed, %GW.Resumed{}}}

  @doc "Переподключиться через `delay_ms` (и случайную добавку клиента): узел останавливается (Р343)."
  def reconnect(delay_ms),
    do: %GW.ServerFrame{kind: {:reconnect, %GW.Reconnect{delay_ms: delay_ms}}}

  def invalid_session(resumable, identify_spread_ms) do
    %GW.ServerFrame{
      kind:
        {:invalid_session,
         %GW.InvalidSession{resumable: resumable, identify_spread_ms: identify_spread_ms}}
    }
  end

  @doc """
  Ответ на `Sync` (Ш5.3б). `account` — строки потока аккаунта с версией больше
  присланной; `guilds` — `{снимок, слать структуру?}`; `channels` — видимые
  каналы `{guild_id, channel_id}` с головами `heads` и видами прочитанного;
  `home` — версия главной и страница, если клиенту её слать (Ш5.4а).
  """
  def synced(session_id, user, account, guilds, channels, heads, read_views, home) do
    %GW.ServerFrame{
      kind:
        {:synced,
         %GW.Synced{
           session_id: session_id,
           user: Proto.user(user, :own),
           account_version: account.version,
           user_settings: account.user_settings && Proto.user_settings(account.user_settings),
           notification_settings: Enum.map(account.notifications, &Proto.notification_settings/1),
           blocks: Enum.map(account.blocks, &Proto.block/1),
           friendships: Enum.map(account.friendships, &friendship/1),
           user_notes: Enum.map(account.user_notes, &struct!(GW.UserNote, &1)),
           direct_groups: Enum.map(account.direct_groups, &Proto.direct_group/1),
           direct_channels: Enum.map(account.direct, &Proto.direct_channel/1),
           pinned_direct_ids: account.pinned_direct_ids,
           users: Enum.map(account.users, &Proto.user/1),
           guilds: Enum.map(guilds, &guild_sync/1),
           visit: account.visit && visit_snapshot(account.visit),
           channel_states:
             for {guild_id, channel_id} <- channels do
               head =
                 Map.get(heads, channel_id, %ChannelState{channel_id: channel_id})

               Proto.channel_state(head, guild_id)
             end,
           read_states: Enum.map(read_views, &Proto.read_state/1),
           instance_version: home.version,
           home: home.page,
           totp_enabled: account.security.totp_enabled,
           passkey_mfa: account.security.passkey_mfa,
           passkeys: Enum.map(account.security.passkeys, &Proto.credential/1),
           # Свои «о себе» и местоимения (Р293).
           about: Proto.own_profile_about(user),
           client_build: home.client_build,
           profile_images: home.profile_images,
           direct_calls: Enum.map(home.direct_calls, &direct_call/1),
           # Беда на сервере (Р298) — только администратору.
           instance_health: home.instance_health && instance_health(home.instance_health)
         }}
    }
  end

  defp instance_health(problems),
    do: %GW.InstanceHealth{problems: Enum.map(problems, &Atom.to_string/1)}

  def instance_health_updated(problems),
    do: {:instance_health_updated, %GW.InstanceHealthUpdated{health: instance_health(problems)}}

  def instance_home_updated(version, page),
    do: {:instance_home_updated, %GW.InstanceHomeUpdated{version: version, page: page}}

  defp guild_sync({snapshot, with_structure?, with_lobby?}) do
    %GW.GuildSync{
      guild_id: snapshot.guild.id,
      version: snapshot.guild.version,
      structure: if(with_structure?, do: guild_structure(snapshot)),
      self_member: Proto.member(snapshot.self_member, snapshot.self_member.user_id),
      member_count: snapshot.member_count,
      online_count: snapshot.online_count,
      lobby_version: snapshot.lobby.version,
      lobby: if(with_lobby?, do: snapshot.lobby.page),
      voice_states: Enum.map(snapshot.voice_states, &voice_state/1),
      threads: Enum.map(snapshot.threads, &Proto.thread/1)
    }
  end

  defp guild_structure(snapshot) do
    %GW.GuildStructure{
      guild: Proto.guild(snapshot.guild),
      channels:
        snapshot.channels
        |> Enum.sort_by(&{&1.parent_id || 0, &1.position})
        |> Enum.map(&Proto.channel/1),
      roles: snapshot.roles |> Enum.sort_by(& &1.position) |> Enum.map(&Proto.role/1),
      emojis: Enum.map(snapshot.emojis, &Proto.guild_emoji/1),
      stickers: Enum.map(snapshot.stickers, &Proto.guild_sticker/1)
    }
  end

  @doc "Ответ на мутацию (Ш5.3г): мимолётный, `seq` 0."
  def mutation_result(result), do: %GW.ServerFrame{kind: {:mutation_result, result}}

  def event(seq, kind), do: %GW.ServerFrame{seq: seq, kind: {:event, %GW.Event{kind: kind}}}

  # Отдельный тип события обходит кэш членства и журнал повторной доставки.
  def visit_event({kind, payload}), do: {:visit_event, %GW.VisitEvent{kind: {kind, payload}}}

  def visit_open(view),
    do: visit_event({:opened, %GW.GuildCreated{snapshot: visit_snapshot(view)}})

  defp visit_snapshot(view) do
    guild = %{
      Proto.guild(view.guild)
      | visiting: true,
        heir_ids: [],
        system_channel_id: 0,
        afk_channel_id: 0
    }

    channels =
      Enum.map(view.channels, fn c ->
        # Видимость уже вычислена по @everyone. Не раскрываем чужие роли и переопределения.
        Proto.channel(%{c | overwrites: [], voice_node_id: 0})
      end)

    %GW.GuildSnapshot{guild: guild, roles: [Proto.role(view.role)], channels: channels}
  end

  def visit_end(id), do: visit_event({:ended, %GW.GuildDeleted{guild_id: id}})

  @doc "Снимок гильдии глазами участника; `pts` каналов — из базы."
  def guild_snapshot(snapshot) do
    guild_id = snapshot.guild.id
    stream_ids = for c <- snapshot.channels, Kitsulan.Guilds.Channel.messages?(c.kind), do: c.id

    states =
      Repo.all(from s in ChannelState, where: s.channel_id in ^stream_ids)
      |> Map.new(&{&1.channel_id, &1})

    %GW.GuildSnapshot{
      guild: Proto.guild(snapshot.guild),
      channels:
        snapshot.channels
        |> Enum.sort_by(&{&1.parent_id || 0, &1.position})
        |> Enum.map(&Proto.channel/1),
      roles: snapshot.roles |> Enum.sort_by(& &1.position) |> Enum.map(&Proto.role/1),
      emojis: Enum.map(snapshot.emojis, &Proto.guild_emoji/1),
      stickers: Enum.map(snapshot.stickers, &Proto.guild_sticker/1),
      self_member: Proto.member(snapshot.self_member, snapshot.self_member.user_id),
      member_count: snapshot.member_count,
      online_count: snapshot.online_count,
      lobby_version: snapshot.lobby.version,
      lobby: snapshot.lobby.page,
      voice_states: Enum.map(snapshot.voice_states, &voice_state/1),
      channel_states:
        for id <- stream_ids do
          state = Map.get(states, id, %ChannelState{channel_id: id, pts: 0, last_message_id: 0})
          Proto.channel_state(state, guild_id)
        end ++ Enum.map(snapshot.threads, &thread_state(&1, guild_id)),
      threads: Enum.map(snapshot.threads, &Proto.thread/1)
    }
  end

  # Голова потока ветки (Р360) — из её свежих счётчиков (`Kitsulan.Threads.with_counts/1`).
  defp thread_state(%{thread: thread}, guild_id) do
    %M.ChannelState{
      guild_id: guild_id,
      channel_id: thread.id,
      pts: thread.pts,
      last_message_id: thread.last_message_id
    }
  end

  @doc "Доменное событие гильдии → вид `Event.kind`; `nil` — клиенту не шлётся."
  # Структура сообщества дошла до версии (Р86) — следом за событиями изменения.
  def guild_event({:structure_version, version}, guild_id, _viewer),
    do: stream_version_kind(:guild, guild_id, version)

  def guild_event({:guild_updated, guild}, _guild_id, _viewer),
    do: {:guild_updated, %GW.GuildUpdated{guild: Proto.guild(guild)}}

  def guild_event({:lobby_updated, lobby}, guild_id, _viewer),
    do:
      {:guild_lobby_updated,
       %GW.GuildLobbyUpdated{guild_id: guild_id, version: lobby.version, page: lobby.page}}

  def guild_event({:guild_deleted, id}, _guild_id, _viewer),
    do: {:guild_deleted, %GW.GuildDeleted{guild_id: id}}

  def guild_event({:channel_created, channel}, guild_id, _viewer) do
    state = %M.ChannelState{guild_id: guild_id, channel_id: channel.id}
    {:channel_created, %GW.ChannelCreated{channel: Proto.channel(channel), state: state}}
  end

  # Канал стал виден после смены прав (Р361): с головой потока — клиент догонит его, как новый.
  def guild_event({:channel_shown, channel}, guild_id, _viewer) do
    head =
      Repo.get(ChannelState, channel.id) ||
        %ChannelState{channel_id: channel.id, pts: 0, last_message_id: 0}

    {:channel_created,
     %GW.ChannelCreated{
       channel: Proto.channel(channel),
       state: Proto.channel_state(head, guild_id)
     }}
  end

  def guild_event({:channel_updated, channel}, _guild_id, _viewer),
    do: {:channel_updated, %GW.ChannelUpdated{channel: Proto.channel(channel)}}

  def guild_event({:channel_deleted, channel_id}, guild_id, _viewer),
    do: {:channel_deleted, %GW.ChannelDeleted{guild_id: guild_id, channel_id: channel_id}}

  def guild_event({:role_created, role}, _guild_id, _viewer),
    do: {:role_created, %GW.RoleCreated{role: Proto.role(role)}}

  def guild_event({:role_updated, role}, _guild_id, _viewer),
    do: {:role_updated, %GW.RoleUpdated{role: Proto.role(role)}}

  def guild_event({:role_deleted, role_id}, guild_id, _viewer),
    do: {:role_deleted, %GW.RoleDeleted{guild_id: guild_id, role_id: role_id}}

  def guild_event({:stickers_updated, stickers}, guild_id, _viewer),
    do:
      {:guild_stickers_updated,
       %GW.GuildStickersUpdated{
         guild_id: guild_id,
         stickers: Enum.map(stickers, &Proto.guild_sticker/1)
       }}

  def guild_event({:emojis_updated, emojis}, guild_id, _viewer),
    do:
      {:guild_emojis_updated,
       %GW.GuildEmojisUpdated{guild_id: guild_id, emojis: Enum.map(emojis, &Proto.guild_emoji/1)}}

  def guild_event({:member_added, member, user}, _guild_id, _viewer),
    do: {:member_added, %GW.MemberAdded{member: Proto.member(member), user: Proto.user(user)}}

  def guild_event({:member_updated, member}, _guild_id, viewer),
    do: {:member_updated, %GW.MemberUpdated{member: Proto.member(member, viewer)}}

  def guild_event({:member_removed, user_id}, guild_id, _viewer),
    do: {:member_removed, %GW.MemberRemoved{guild_id: guild_id, user_id: user_id}}

  def guild_event({:message_created, message, pts, people}, guild_id, viewer) do
    {:message_created,
     %GW.MessageCreated{
       message: Proto.message(message, guild_id, viewer, people.replies),
       pts: pts,
       users: Enum.map(people.users, &Proto.user/1),
       members: Enum.map(people.members, &Proto.member/1)
     }}
  end

  def guild_event({:message_updated, message, pts, people}, guild_id, viewer) do
    {:message_updated,
     %GW.MessageUpdated{
       message: Proto.message(message, guild_id, viewer, people.replies),
       pts: pts,
       users: Enum.map(people.users, &Proto.user/1),
       members: Enum.map(people.members, &Proto.member/1)
     }}
  end

  def guild_event({:messages_deleted, channel_id, ids, pts}, guild_id, _viewer) do
    {:messages_deleted,
     %GW.MessagesDeleted{guild_id: guild_id, channel_id: channel_id, message_ids: ids, pts: pts}}
  end

  def guild_event({:reaction_updated, r}, guild_id, _viewer) do
    {:reaction_updated,
     %GW.ReactionUpdated{
       guild_id: guild_id,
       channel_id: r.channel_id,
       message_id: r.message_id,
       user_id: r.user_id,
       emoji: r.emoji,
       added: r.added,
       count: r.count,
       pts: r.pts
     }}
  end

  def guild_event({:reactions_cleared, r}, guild_id, _viewer) do
    {:reactions_cleared,
     %GW.ReactionsCleared{
       guild_id: guild_id,
       channel_id: r.channel_id,
       message_id: r.message_id,
       emoji: r.emoji,
       pts: r.pts
     }}
  end

  def guild_event({:pin_updated, p}, guild_id, _viewer) do
    {:pin_updated,
     %GW.PinUpdated{
       guild_id: guild_id,
       channel_id: p.channel_id,
       message_id: p.message_id,
       user_id: p.user_id,
       pinned_at_ms: Proto.to_ms(p.pinned_at),
       pts: p.pts
     }}
  end

  # Ветки (Р360): ветка уже глазами получателя (`Kitsulan.Guilds.Fanout`).
  def guild_event({:thread_created, view, newly}, guild_id, _viewer) do
    {:thread_created,
     %GW.ThreadCreated{
       thread: Proto.thread(view),
       state: thread_state(view, guild_id),
       newly_created: newly
     }}
  end

  def guild_event({:thread_updated, view}, _guild_id, _viewer),
    do: {:thread_updated, %GW.ThreadUpdated{thread: Proto.thread(view)}}

  def guild_event({:thread_deleted, thread}, guild_id, _viewer),
    do:
      {:thread_deleted,
       %GW.ThreadDeleted{guild_id: guild_id, thread_id: thread.id, parent_id: thread.parent_id}}

  def guild_event({:thread_member_updated, thread_id, user_id, member}, guild_id, _viewer) do
    member =
      if member,
        do: Proto.thread_member(member),
        else: %Kitsulan.Thread.V1.ThreadMember{thread_id: thread_id, user_id: user_id}

    {:thread_member_updated, %GW.ThreadMemberUpdated{guild_id: guild_id, member: member}}
  end

  def guild_event({:thread_members_updated, thread_id, count, added, removed}, guild_id, _viewer) do
    {:thread_members_updated,
     %GW.ThreadMembersUpdated{
       guild_id: guild_id,
       thread_id: thread_id,
       member_count: count,
       added: Enum.map(added, &Proto.thread_member_entry/1),
       removed_user_ids: removed
     }}
  end

  def guild_event({:thread_list_sync, views}, guild_id, _viewer) do
    {:thread_list_sync,
     %GW.ThreadListSync{
       guild_id: guild_id,
       threads: Enum.map(views, &Proto.thread/1),
       states: Enum.map(views, &thread_state(&1, guild_id))
     }}
  end

  def guild_event({:thread_member_list, thread_id, members}, guild_id, _viewer) do
    {:thread_member_list,
     %GW.ThreadMemberList{
       guild_id: guild_id,
       thread_id: thread_id,
       members: Enum.map(members, &Proto.thread_member_entry/1)
     }}
  end

  def guild_event(_event, _guild_id, _viewer), do: nil

  def guild_created(snapshot), do: {:guild_created, %GW.GuildCreated{snapshot: snapshot}}

  def guild_gone(guild_id, unavailable),
    do: {:guild_deleted, %GW.GuildDeleted{guild_id: guild_id, unavailable: unavailable}}

  def read_state_updated(view),
    do: {:read_state_updated, %GW.ReadStateUpdated{read_state: Proto.read_state(view)}}

  def direct_group_changed(id, group),
    do:
      {:direct_group_changed,
       %GW.DirectGroupChanged{channel_id: id, group: Proto.direct_group(group)}}

  def direct_pins_updated(ids),
    do: {:direct_pins_updated, %GW.DirectPinsUpdated{channel_ids: ids}}

  def direct_channel_closed(channel_id),
    do: {:direct_channel_closed, %GW.DirectChannelClosed{channel_id: channel_id}}

  def direct_channel_created(view) do
    {:direct_channel_created,
     %GW.DirectChannelCreated{
       channel: Proto.direct_channel(view),
       state: Proto.channel_state(view.state, 0),
       peer: Proto.user(view.peer)
     }}
  end

  def direct_channel_updated(channel_id, peer_id, can_send) do
    {:direct_channel_updated,
     %GW.DirectChannelUpdated{
       channel: %Kitsulan.Direct.V1.DirectChannel{
         channel_id: channel_id,
         peer_id: peer_id,
         can_send: can_send
       }
     }}
  end

  @doc "Профиль изменился. Полные сведения, включая зону, — только своим устройствам."
  def user_updated(user, own? \\ false),
    do:
      {:user_updated,
       %GW.UserUpdated{
         user: Proto.user(user, if(own?, do: :own, else: :public)),
         about: if(own?, do: Proto.own_profile_about(user))
       }}

  defp friendship(f) do
    %Kitsulan.Relationship.V1.Friendship{
      user_id: f.user_id,
      state:
        Map.fetch!(
          %{
            friend: :FRIENDSHIP_STATE_FRIEND,
            incoming: :FRIENDSHIP_STATE_INCOMING,
            outgoing: :FRIENDSHIP_STATE_OUTGOING
          },
          f.state
        ),
      nickname: f.nickname || "",
      share_voice_activity: f.share_voice_activity,
      friend_shares_voice_activity: f.friend_shares_voice_activity,
      since_ms: Kitsulan.Time.to_ms(f.since)
    }
  end

  def friendship_updated(id, nil),
    do: {:friendship_updated, %Kitsulan.Relationship.V1.Friendship{user_id: id}}

  def friendship_updated(id, f) do
    [user] = Kitsulan.Messages.Store.users([id])
    {:friendship_updated, %{friendship(f) | user: Proto.user(user)}}
  end

  def block_updated(block),
    do: {:block_updated, %GW.BlockUpdated{user_id: block.blocked_id, blocked: block.blocked}}

  @doc "Поток дошёл до версии (Ш5.3б): `:account` — id пользователя, `:guild` — сообщества."
  def stream_version(kind, id, version), do: stream_version_kind(kind, id, version)

  defp stream_version_kind(kind, id, version) do
    {:stream_version, %GW.StreamVersion{kind: stream_kind(kind), id: id, version: version}}
  end

  defp stream_kind(:account), do: :STREAM_KIND_ACCOUNT
  defp stream_kind(:guild), do: :STREAM_KIND_GUILD

  def clients_reload, do: {:client_update, %GW.ClientUpdate{force_reload: true}}

  def client_update(build, urgent),
    do: {:client_update, %GW.ClientUpdate{build: build, urgent: urgent}}

  def account_security_updated(security) do
    {:account_security_updated,
     %GW.AccountSecurityUpdated{
       totp_enabled: security.totp_enabled,
       passkey_mfa: security.passkey_mfa,
       passkeys: Enum.map(security.passkeys, &Proto.credential/1)
     }}
  end

  # Новый вход (Р317): новое устройство, его адрес и, при входе с другого устройства, кто подтвердил.
  def new_login(%{device: device, remote_ip: remote_ip, approved_by: approved_by}) do
    {:new_login,
     %GW.NewLogin{
       device_id: device.id,
       device_name: device.name,
       client: Proto.client_info(device.client_kind, device.client_version),
       remote_ip: remote_ip,
       approved_by_device_id: approved_by || 0
     }}
  end

  def user_settings_updated(setting),
    do: {:user_settings_updated, %GW.UserSettingsUpdated{settings: Proto.user_settings(setting)}}

  def user_note_updated(target_id, note),
    do: {:user_note_updated, %GW.UserNote{target_id: target_id, note: note}}

  def inbox_changed(bookmarks, dismissed),
    do: {:inbox_changed, %GW.InboxChanged{bookmarks_changed: bookmarks, dismissed_ids: dismissed}}

  def notification_settings_updated(setting) do
    {:notification_settings_updated,
     %GW.NotificationSettingsUpdated{settings: Proto.notification_settings(setting)}}
  end

  # --- Мимолётное (seq 0, вне буфера повтора) ---

  @statuses %{
    online: :PRESENCE_STATUS_ONLINE,
    idle: :PRESENCE_STATUS_IDLE,
    do_not_disturb: :PRESENCE_STATUS_DO_NOT_DISTURB,
    offline: :PRESENCE_STATUS_OFFLINE
  }

  def presence_status(status), do: Map.fetch!(@statuses, status)

  @doc "Статус из кадра клиента; UNSPECIFIED и незнакомое — «в сети»."
  def status_from_proto(value) do
    Enum.find_value(@statuses, :online, fn {status, proto} -> if proto == value, do: status end)
  end

  @doc "Присутствие (`t:Kitsulan.Presence.t/0`); погасший статус-текст не уходит (Р293)."
  def presence(user_id, {status, mobile, custom}) do
    %GW.Presence{
      user_id: user_id,
      status: presence_status(status),
      mobile: mobile,
      custom_status: Proto.custom_status(custom)
    }
  end

  def presence_updated(user_id, presence),
    do: {:presence_updated, %GW.PresenceUpdated{presence: presence(user_id, presence)}}

  def typing_started(guild_id, channel_id, user_id, ttl_ms) do
    {:typing_started,
     %GW.TypingStarted{
       guild_id: guild_id,
       channel_id: channel_id,
       user_id: user_id,
       ttl_ms: ttl_ms
     }}
  end

  # --- Голос (Ш7) ---

  @voice_rejects %{
    permission_denied: :VOICE_REJECT_REASON_PERMISSION_DENIED,
    channel_full: :VOICE_REJECT_REASON_CHANNEL_FULL,
    instance_full: :VOICE_REJECT_REASON_INSTANCE_FULL,
    unavailable: :VOICE_REJECT_REASON_UNAVAILABLE,
    e2e_required: :VOICE_REJECT_REASON_E2E_REQUIRED,
    e2e_stale: :VOICE_REJECT_REASON_E2E_STALE,
    connection_limit: :VOICE_REJECT_REASON_CONNECTION_LIMIT
  }

  @doc "Голосовое состояние (`Kitsulan.Guilds.Voice`) в виде контракта."
  def voice_state(view) do
    %GW.VoiceState{
      guild_id: view.guild_id,
      channel_id: view.channel_id,
      user_id: view.user_id,
      connection_id: view.connection_id,
      mute: view.mute,
      deaf: view.deaf,
      self_mute: view.self_mute,
      self_deaf: view.self_deaf,
      self_video: view.self_video,
      self_stream: view.self_stream,
      suppress: view.suppress,
      stage_id: view[:stage_id],
      stage_topic: Map.get(view, :stage_topic, ""),
      request_to_speak_ms: Map.get(view, :request_to_speak_ms, 0),
      watching: Map.get(view, :watching, []),
      user: view.user && Proto.user(view.user),
      member: view.member && Proto.member(view.member)
    }
  end

  @doc "Уход из голоса — для сессии, которая знает лишь, кто был."
  def voice_left(guild_id, user_id, connection_id) do
    %{
      guild_id: guild_id,
      channel_id: 0,
      user_id: user_id,
      connection_id: connection_id,
      mute: false,
      deaf: false,
      self_mute: false,
      self_deaf: false,
      self_video: false,
      self_stream: false,
      suppress: false,
      user: nil,
      member: nil
    }
  end

  def voice_state_updated(view),
    do: {:voice_state_updated, %GW.VoiceStateUpdated{state: voice_state(view)}}

  @doc "Звонок в личном канале (`Kitsulan.Direct.Call.view/1`) в виде контракта (Р283)."
  def direct_call(view) do
    %GW.DirectCall{
      channel_id: view.channel_id,
      message_id: view.message_id,
      ringing: view.ringing,
      voice_node: view.voice_node,
      voice_states: Enum.map(view.voice_states, &voice_state/1)
    }
  end

  def direct_call_updated(view),
    do: {:direct_call_updated, %GW.DirectCallUpdated{call: direct_call(view)}}

  def direct_call_ended(channel_id),
    do: {:direct_call_ended, %GW.DirectCallEnded{channel_id: channel_id}}

  def voice_server_updated(info) do
    {:voice_server_updated,
     %GW.VoiceServerUpdated{
       guild_id: info.guild_id,
       channel_id: info.channel_id,
       connection_id: info.connection_id,
       token: info.token,
       endpoint: info.endpoint,
       e2ee: Map.get(info, :e2ee, false)
     }}
  end

  @doc "Вход в зашифрованный звонок (Р369): место за подключением удержано, нужен блок журнала."
  def voice_connection_reserved(info) do
    {:voice_connection_reserved,
     %GW.VoiceConnectionReserved{
       guild_id: info.guild_id,
       channel_id: info.channel_id,
       connection_id: info.connection_id
     }}
  end

  @doc "Журнал зашифрованного звонка изменился (Ш7д, `Kitsulan.Voice.E2E`)."
  def call_chain_updated(view) do
    {:call_chain_updated,
     %GW.CallChainUpdated{
       guild_id: view.guild_id,
       channel_id: view.channel_id,
       blocks: view.blocks,
       height: view.height,
       broadcasts: view.broadcasts,
       broadcast_offset: view.broadcast_offset,
       departed: view.departed
     }}
  end

  def voice_rejected(guild_id, channel_id, reason) do
    {:voice_rejected,
     %GW.VoiceRejected{
       guild_id: guild_id,
       channel_id: channel_id,
       reason: Map.get(@voice_rejects, reason, :VOICE_REJECT_REASON_UNSPECIFIED)
     }}
  end

  @doc "Головы каналов вне фокуса в пассивном режиме (Р367): `[{guild_id, ChannelState}]`."
  def channel_heads(heads) do
    {:channel_heads,
     %GW.ChannelHeads{
       heads: for({guild_id, head} <- heads, do: Proto.channel_state(head, guild_id))
     }}
  end

  def guild_counts(guild_id, members, online) do
    {:guild_counts_updated,
     %GW.GuildCountsUpdated{guild_id: guild_id, member_count: members, online_count: online}}
  end

  def members_chunk(guild_id, rows, nonce) do
    {:members_chunk,
     %GW.MembersChunk{
       guild_id: guild_id,
       members: Enum.map(rows, &Proto.member(&1.member)),
       users: Enum.map(rows, &Proto.user(&1.user)),
       presences: Enum.map(rows, &presence(&1.user.id, &1.presence)),
       nonce: nonce,
       done: true
     }}
  end

  @doc "Обновление списка участников (`t:Kitsulan.Guilds.MemberList.update/0`)."
  def member_list_update(guild_id, update) do
    {:member_list_update,
     %GW.MemberListUpdate{
       guild_id: guild_id,
       channel_id: update.channel_id,
       list_id: update.list_id,
       member_count: update.member_count,
       online_count: update.online_count,
       groups: Enum.map(update.groups, fn {group, count} -> list_group(group, count) end),
       syncs:
         Enum.map(update.syncs, fn {{first, last}, rows} ->
           %GW.MemberListSync{
             range: %GW.RowRange{start: first, end: last},
             rows: Enum.map(rows, &list_row/1)
           }
         end),
       # Построчно (Р372) — подписчику с `row_ops`.
       version: Map.get(update, :version, 0),
       base: Map.get(update, :base),
       ops: Enum.map(Map.get(update, :ops, []), &list_op/1),
       ranges:
         for(
           {first, last} <- Map.get(update, :ranges, []),
           do: %GW.RowRange{start: first, end: last}
         )
     }}
  end

  # Вставка без строки — строка окну не нужна, только сдвиг.
  defp list_op({:insert, index, nil}),
    do: %GW.MemberListOp{index: index, op: {:insert, %GW.MemberListRow{}}}

  defp list_op({:insert, index, row}),
    do: %GW.MemberListOp{index: index, op: {:insert, list_row(row)}}

  defp list_op({:update, index, row}),
    do: %GW.MemberListOp{index: index, op: {:update, list_row(row)}}

  defp list_op({:delete, index}), do: %GW.MemberListOp{index: index, op: {:delete, true}}

  defp list_row({:group, group, count}),
    do: %GW.MemberListRow{kind: {:group, list_group(group, count)}}

  defp list_row({:member, member, user, {status, mobile, custom}}) do
    %GW.MemberListRow{
      kind:
        {:member,
         %GW.MemberListMember{
           member: Proto.member(member),
           user: Proto.user(user),
           status: presence_status(status),
           mobile: mobile,
           custom_status: Proto.custom_status(custom)
         }}
    }
  end

  defp list_group({:role, role_id}, count),
    do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ROLE, role_id: role_id, count: count}

  defp list_group(:online, count),
    do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ONLINE, count: count}

  defp list_group(:offline, count),
    do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_OFFLINE, count: count}

  def rate_limited(retry_after_ms),
    do: %GW.ServerFrame{kind: {:rate_limited, %GW.RateLimited{retry_after_ms: retry_after_ms}}}
end
