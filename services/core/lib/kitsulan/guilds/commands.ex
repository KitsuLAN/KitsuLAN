defmodule Kitsulan.Guilds.Commands do
  @moduledoc """
  Команды гильдии — функции над `Kitsulan.Guilds.State`, которые выполняет
  её процесс (`Kitsulan.Guilds.Server`). Каждая проверяет права по состоянию,
  пишет в базу и возвращает `{:ok, ответ, новое_состояние, события}` или
  `{:error, %Kitsulan.Error{}}`.

  Не участнику гильдия не видна: вместо отказа в правах он получает
  NOT_FOUND, чтобы по ответам нельзя было перебирать чужие гильдии.
  """

  import Bitwise, only: [|||: 2, &&&: 2, bnot: 1]
  import Ecto.Query

  alias Kitsulan.{Account, Error, Files, Pages, Repo, Secret, Snowflake}

  alias Kitsulan.Guilds.{
    Ban,
    Channel,
    ChannelNames,
    Forum,
    Heirs,
    Images,
    Invite,
    Lobby,
    Mature,
    Member,
    MemberProfile,
    Overwrite,
    Permissions,
    Role,
    State,
    Timeouts,
    TwoFactor,
    Vanity,
    Verification
  }

  alias Kitsulan.Page.V1, as: P
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.Commands, as: MessageCommands
  alias Kitsulan.Messages.Stream

  @image_keys Kitsulan.Guilds.Images.keys()
  @max_channels 500
  @max_roles 250
  @max_guilds_per_user 100
  # Медленный режим — до 6 часов, как в Discord.
  @max_slowmode_ms 6 * 3_600_000

  # --- Гильдия ---

  def update_guild(%State{} = state, actor, attrs) do
    with :ok <- require_guild(state, actor, :manage_guild),
         :ok <- Kitsulan.Guilds.Visit.check_owner(state, actor, attrs),
         {:ok, changes} <- guild_changes(state, attrs) do
      changes = changes ++ Images.changes(attrs)
      guild = state.guild |> Ecto.Changeset.change(changes) |> Repo.update!()

      guild =
        if Enum.any?(
             [:name, :nsfw, :content_warning, :content_warning_text],
             &(Map.fetch!(guild, &1) != Map.fetch!(state.guild, &1))
           ) do
          Kitsulan.Guilds.Directory.clear(guild.id)
          %{guild | media_filter_required: false}
        else
          guild
        end

      if (state.guild.visits_enabled and not guild.visits_enabled) or
           (not state.guild.invites_paused and guild.invites_paused) or
           (not state.guild.nsfw and guild.nsfw) or
           (not state.guild.content_warning and guild.content_warning) do
        Kitsulan.Guilds.Visit.clear(guild.id)
      end

      # Команда структуры — в транзакции: отпуск картинок (Р282, Р289) и новые имена каналов уходят вместе с
      # записью.
      Files.release_profile_images!(Images.released(state.guild, attrs))
      {channels, renamed} = fit_channel_names(guild, state.channels)

      # Запрет личных сообщений сменился (Р364) — сессии участников пересчитают `can_send` личных каналов.
      direct =
        if guild.member_dms_disabled != state.guild.member_dms_disabled,
          do: [:direct_rules_changed],
          else: []

      {:ok, guild, %{state | guild: guild, channels: channels},
       [{:guild_updated, guild} | Enum.map(renamed, &{:channel_updated, &1})] ++ direct}
    end
  end

  # «Гибкие имена» выключили (Р364) — имена текстовых и новостных каналов по правилам, как у Fluxer.
  defp fit_channel_names(%{flexible_channel_names: true}, channels), do: {channels, []}

  defp fit_channel_names(guild, channels) do
    renamed =
      for {_id, %Channel{} = channel} <- channels,
          name = ChannelNames.fit(guild, channel.kind, channel.name),
          name != channel.name do
        %{
          Repo.update!(Ecto.Changeset.change(channel, name: name))
          | overwrites: channel.overwrites
        }
      end

    {Enum.reduce(renamed, channels, &Map.put(&2, &1.id, &1)), renamed}
  end

  def list_incoming_webhooks(state, actor) do
    with :ok <- require_guild(state, actor, :manage_webhooks) do
      channels =
        for {id, %{kind: kind}} <- state.channels,
            kind in [:text, :news],
            MessageCommands.require_channel(state, actor, id, [:view_channel, :manage_webhooks]) ==
              :ok,
            do: id

      hooks =
        Repo.all(
          from h in "incoming_webhooks",
            where: h.guild_id == ^state.guild.id and h.channel_id in ^channels,
            order_by: [h.channel_id, h.id],
            select: %{id: h.id, name: h.name, channel_id: h.channel_id}
        )

      {:ok, hooks, state, []}
    end
  end

  @doc "Есть ли у участника право `manage_guild` — до загрузки значка (Р282)."
  def may_manage(%State{} = state, actor) do
    with :ok <- require_guild(state, actor, :manage_guild), do: {:ok, :ok, state, []}
  end

  @doc "Право на роли — для паспорта значка роли (Р292) до загрузки."
  def may_manage_roles(%State{} = state, actor) do
    with :ok <- require_guild(state, actor, :manage_roles), do: {:ok, :ok, state, []}
  end

  @doc """
  Заменить лобби (Ш5.4в2, Р169): только с `manage_guild`, страница целиком
  против версии, которую правили; другая — ответ `{:conflict, версия,
  страница}` без изменений. Писатель у лобби один — процесс сообщества,
  поэтому версию сверяет память. `own_host` — домен инстанса (Р118).
  """
  def update_lobby(%State{} = state, actor, expected_version, %P.Page{} = page, own_host) do
    with :ok <- require_guild(state, actor, :manage_guild),
         {:ok, page} <- Pages.check(page, :lobby, own_host: own_host) do
      %{version: current, page: current_page} = state.lobby

      if current != expected_version do
        {:ok, {:conflict, current, current_page}, state, []}
      else
        version = current + 1

        Repo.insert!(
          %Lobby{
            guild_id: state.guild.id,
            version: version,
            page: P.Page.encode(page),
            updated_by: actor
          },
          on_conflict: {:replace, [:version, :page, :updated_by, :updated_at]},
          conflict_target: :guild_id
        )

        lobby = %{version: version, page: page}
        {:ok, {:updated, version, page}, %{state | lobby: lobby}, [{:lobby_updated, lobby}]}
      end
    end
  end

  def delete_guild(%State{} = state, actor) do
    if Permissions.owner?(state, actor) do
      # Мягко (REVIEW_db.md § 7.3): сообщество сразу недоступно, а сообщения и
      # строки стирает порциями уборка (Kitsulan.Janitor), не одна транзакция.
      # Свой адрес (Р364) освобождается сразу: его может занять другое сообщество.
      Repo.transaction(fn ->
        Kitsulan.Guilds.Visit.clear(state.guild.id)
        Kitsulan.Guilds.Directory.clear(state.guild.id)
        Repo.delete_all(from i in "guild_bots", where: i.guild_id == ^state.guild.id)
        Repo.delete_all(from i in Invite, where: i.guild_id == ^state.guild.id and i.vanity)

        state.guild
        |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(), vanity_code: nil)
        |> Repo.update!()
      end)

      {:stop, :deleted, [{:guild_deleted, state.guild.id}]}
    else
      deny_or_hide(state, actor, "удалить гильдию может только владелец")
    end
  end

  @doc """
  Передать владение участнику (Р78). Пароль владельца проверяет вызывающий
  (`Kitsulan.Guilds.transfer_ownership/4`) до процесса гильдии: Argon2 не
  держит процесс.
  """
  def transfer_ownership(%State{} = state, actor, user_id) do
    cond do
      not Permissions.owner?(state, actor) ->
        deny_or_hide(state, actor, "передать владение может только владелец")

      not Map.has_key?(state.members, user_id) ->
        {:error, Error.new(:not_found, "участник не найден")}

      user_id == actor ->
        {:ok, state.guild, state, []}

      Repo.one(
        from u in User,
          where: u.id == ^user_id,
          select: not is_nil(u.self_disabled_at),
          lock: "FOR SHARE"
      ) ->
        {:error, Error.new(:permission_denied, "этот человек временно отключил учётную запись")}

      # Удаляет учётную запись (Р287): сообщество осталось бы без владельца.
      Repo.exists?(from u in User, where: u.id == ^user_id and not is_nil(u.deletion_at)) ->
        {:error, Error.new(:permission_denied, "этот человек удаляет учётную запись")}

      true ->
        Kitsulan.Guilds.Directory.clear(state.guild.id)

        guild =
          state.guild
          |> Ecto.Changeset.change(owner_id: user_id, media_filter_required: false)
          |> Repo.update!()

        {:ok, guild, %{state | guild: guild}, [{:guild_updated, guild}, :permissions_changed]}
    end
  end

  @doc """
  Требование второго фактора от модераторов (Р364, `Kitsulan.Guilds.TwoFactor`) — только владелец; включить —
  только со своим вторым фактором. Подтверждение паролем или ключом проверил вызывающий
  (`Kitsulan.Guilds.set_second_factor_required/4`). Права меняются у всех: каждой сессии — разница видимого.
  """
  def set_second_factor_required(%State{} = state, actor, required) do
    cond do
      not Permissions.owner?(state, actor) ->
        deny_or_hide(state, actor, "требование второго фактора меняет только владелец")

      required == state.guild.second_factor_required ->
        {:ok, state.guild, state, []}

      required and not TwoFactor.has?(actor) ->
        {:error,
         Error.new(:failed_precondition, "сначала включите второй фактор себе",
           reason: :second_factor_required
         )}

      true ->
        guild =
          state.guild |> Ecto.Changeset.change(second_factor_required: required) |> Repo.update!()

        {:ok, guild, %{state | guild: guild}, [{:guild_updated, guild}, :permissions_changed]}
    end
  end

  @doc """
  Второй фактор человека появился или пропал (`Kitsulan.Guilds.second_factor_changed/1`): участник — с новой
  отметкой; требует ли его сообщество — права меняются, каждой сессии разница видимого.
  """
  def second_factor_changed(%State{} = state, user_id, present) do
    case Map.fetch(state.members, user_id) do
      {:ok, %{second_factor: ^present}} ->
        {:ok, :unchanged, state, []}

      {:ok, member} ->
        state = put_in(state.members[user_id], %{member | second_factor: present})
        events = if state.guild.second_factor_required, do: [:permissions_changed], else: []
        {:ok, :changed, state, events}

      :error ->
        {:ok, :unchanged, state, []}
    end
  end

  # --- Наследники (Р288, `Kitsulan.Guilds.Heirs`) ---

  @doc """
  Очередь наследников и срок отсутствия — только владелец. Наследник — участник, не сам владелец,
  не бот, не отключён и не удаляет учётную запись; до трёх, без повторов.
  """
  def set_heirs(%State{} = state, actor, heir_ids, days) do
    cond do
      not Permissions.owner?(state, actor) ->
        deny_or_hide(state, actor, "наследников назначает только владелец")

      days not in Heirs.days() ->
        {:error, Error.invalid("inherit_after_days", "0, 30, 90 или 180 дней")}

      length(heir_ids) > Heirs.max_heirs() ->
        {:error, Error.invalid("heir_ids", "не больше трёх наследников")}

      Enum.uniq(heir_ids) != heir_ids ->
        {:error, Error.invalid("heir_ids", "наследник в очереди один раз")}

      actor in heir_ids ->
        {:error, Error.invalid("heir_ids", "владелец не наследует сам себе")}

      not Enum.all?(heir_ids, &Map.has_key?(state.members, &1)) ->
        {:error, Error.invalid("heir_ids", "наследник — участник сообщества")}

      Enum.any?(heir_ids, &state.members[&1].temporary) ->
        {:error, Error.invalid("heir_ids", "временный участник наследником не становится")}

      MapSet.size(Heirs.eligible(heir_ids)) != length(heir_ids) ->
        {:error,
         Error.invalid(
           "heir_ids",
           "наследник не может быть ботом, отключённым или удаляющим учётную запись"
         )}

      true ->
        save_heirs(state, heir_ids, days)
    end
  end

  @doc "Человек больше не наследник: отказался, ушёл, исключён, забанен. Не был — без изменений."
  def drop_heir(%State{} = state, user_id) do
    if user_id in state.guild.heir_ids,
      do:
        save_heirs(
          state,
          List.delete(state.guild.heir_ids, user_id),
          state.guild.inherit_after_days
        ),
      else: {:ok, state.guild, state, []}
  end

  @doc """
  Передать владение первому в очереди, кто ещё действующий участник, — если повод ещё держится
  (`Kitsulan.Guilds.Heirs.reason_holds?/3`). Ответ — новый владелец или `nil`.
  """
  def inherit(%State{guild: guild} = state, reason) do
    owner = guild.owner_id
    eligible = Heirs.eligible(guild.heir_ids)

    heir =
      Enum.find(
        guild.heir_ids,
        &(Map.has_key?(state.members, &1) and MapSet.member?(eligible, &1))
      )

    if heir != nil and Heirs.reason_holds?(reason, owner, guild) do
      Kitsulan.Guilds.Directory.clear(guild.id)

      updated =
        guild
        |> Ecto.Changeset.change(
          owner_id: heir,
          media_filter_required: false,
          heir_ids: List.delete(guild.heir_ids, heir)
        )
        |> Repo.update!()

      # Запись в журнал действий — проекцией (`AuditTrail`, Р363).
      {:ok, heir, %{state | guild: updated}, [{:guild_updated, updated}, :permissions_changed]}
    else
      {:ok, nil, state, []}
    end
  end

  defp save_heirs(%State{guild: guild} = state, heir_ids, days) do
    if {guild.heir_ids, guild.inherit_after_days} == {heir_ids, days} do
      {:ok, guild, state, []}
    else
      updated =
        guild
        |> Ecto.Changeset.change(heir_ids: heir_ids, inherit_after_days: days)
        |> Repo.update!()

      {:ok, updated, %{state | guild: updated}, [{:guild_updated, updated}]}
    end
  end

  # --- Каналы ---

  @doc """
  Канал сразу целиком — с темой, NSFW, медленным режимом и своими
  переопределениями: закрытый канал ни мгновения не бывает открытым.
  """
  def create_channel(%State{} = state, actor, attrs) do
    overwrites = Map.get(attrs, :overwrites, [])

    with :ok <- require_guild(state, actor, :manage_channels),
         :ok <- below_limit(map_size(state.channels), @max_channels, :channel_limit),
         {:ok, name} <- check_name(attrs.name, "name", 100),
         :ok <- check_kind(attrs.kind),
         name = ChannelNames.fit(state.guild, attrs.kind, name),
         :ok <- check_parent(state, attrs.kind, attrs.parent_id),
         {:ok, extra} <- new_channel_extras(attrs),
         {:ok, url} <- Channel.link_url(attrs.kind, attrs[:url]),
         {:ok, forum} <- Forum.apply_settings(attrs.kind, nil, attrs[:forum], state.emojis),
         :ok <- if(overwrites == [], do: :ok, else: require_guild(state, actor, :manage_roles)),
         :ok <- check_overwrites(state, actor, [], overwrites, attrs.parent_id),
         {:ok, forum} <- feedback_forum(state, actor, attrs, forum, overwrites) do
      position = attrs[:position] || next_channel_position(state, attrs.parent_id)
      id = Snowflake.next_id()
      rows = Enum.map(overwrites, &overwrite_row(id, &1))

      channel =
        Repo.transaction(fn ->
          Stream.insert!(id, :guild)

          channel =
            Repo.insert!(
              struct(
                %Channel{
                  id: id,
                  guild_id: state.guild.id,
                  parent_id: attrs.parent_id,
                  kind: attrs.kind,
                  forum: forum,
                  url: url,
                  name: name,
                  position: position
                },
                extra
              )
            )

          Enum.each(rows, &Repo.insert!/1)
          %{channel | overwrites: rows}
        end)
        |> elem(1)

      state = put_in(state.channels[channel.id], channel)
      {:ok, channel, state, [{:channel_created, channel}]}
    end
  end

  # А9. Права канала и признак форума сохраняются одной транзакцией.
  defp feedback_forum(state, actor, %{feedback: true, kind: :forum}, forum, overwrites) do
    with :ok <- require_guild(state, actor, :administrator),
         :ok <- feedback_access(state.guild.id, overwrites, true) do
      {:ok, %{forum | feedback: true}}
    end
  end

  defp feedback_forum(_, _, %{feedback: true}, _, _),
    do: {:error, Error.invalid("forum.feedback", "нужен форум")}

  defp feedback_forum(_, _, _, forum, _), do: {:ok, forum}

  # Нельзя открыть отчёты через синхронизацию с категорией. Снять доступ
  # роли можно, тогда форум остаётся доступен только администраторам.
  defp check_feedback(state, actor, %{forum: %{feedback: true}}, overwrites) do
    with :ok <- require_guild(state, actor, :administrator),
         do: feedback_access(state.guild.id, overwrites, false)
  end

  defp check_feedback(_, _, _, _), do: :ok

  defp feedback_access(guild_id, overwrites, creating) do
    {everyone, others} =
      Enum.split_with(overwrites, &(&1.target == :role and &1.target_id == guild_id))

    closed =
      case everyone do
        [%{allow: allow, deny: deny}] ->
          Permissions.has?(deny, :view_channel) and not Permissions.has?(allow, :view_channel)

        _ ->
          false
      end

    tester =
      case others do
        [%{target: :role, allow: allow}] -> Permissions.has?(allow, :view_channel)
        [] -> not creating
        _ -> false
      end

    if closed and tester,
      do: :ok,
      else:
        {:error,
         Error.invalid(
           "overwrites",
           "для форума ошибок закройте доступ @everyone и выберите одну роль тестировщиков"
         )}
  end

  defp new_channel_extras(attrs) do
    topic = Map.get(attrs, :topic, "")
    nsfw = Map.get(attrs, :nsfw, false)
    slowmode_ms = Map.get(attrs, :slowmode_ms, 0)
    user_limit = Map.get(attrs, :user_limit, 0)
    bitrate = Map.get(attrs, :bitrate, 0)
    e2ee = Map.get(attrs, :e2ee, false)
    voice_node = Map.get(attrs, :voice_node, 0)
    connection_limit = Map.get(attrs, :voice_connection_limit, 0)
    thread_archive = Map.get(attrs, :default_auto_archive_minutes, 0)
    thread_slowmode = Map.get(attrs, :default_thread_slowmode_ms, 0)

    cond do
      Forum.forum?(attrs.kind) and String.length(topic) > 4096 ->
        {:error, Error.invalid("topic", "правила форума до 4096 символов")}

      (thread_archive != 0 or thread_slowmode != 0) and
          attrs.kind not in [:text, :news, :forum, :media] ->
        {:error,
         Error.invalid(
           "default_auto_archive_minutes",
           "этот канал не поддерживает ветки"
         )}

      error = Channel.thread_defaults_error(thread_archive, thread_slowmode) ->
        {:error, error}

      (user_limit != 0 or bitrate != 0) and attrs.kind not in [:voice, :stage, :broadcast] ->
        {:error, Error.invalid("user_limit", "предел и битрейт — только у голосового канала")}

      e2ee and attrs.kind != :voice ->
        {:error, Error.invalid("e2ee", "шифрование звонка — только у голосового канала")}

      voice_node != 0 and attrs.kind not in [:voice, :stage, :broadcast] ->
        {:error, Error.invalid("voice_node", "узел звонков — только у голосового канала")}

      connection_limit != 0 and attrs.kind != :voice ->
        {:error, connection_limit_error()}

      connection_limit != 0 and not connection_limit?(connection_limit) ->
        {:error, connection_limit_error()}

      error = voice_limits_error(attrs.kind, user_limit, bitrate) ->
        {:error, error}

      error = voice_node_error(voice_node, e2ee) ->
        {:error, error}

      nsfw and attrs.kind != :link and not Forum.supports_chat_settings?(attrs.kind) ->
        {:error, Error.invalid("nsfw", "недоступно для этого вида канала")}

      slowmode_ms > 0 and not Forum.supports_chat_settings?(attrs.kind) ->
        {:error, Error.invalid("slowmode_ms", "недоступно для этого вида канала")}

      slowmode_ms > @max_slowmode_ms ->
        {:error, Error.invalid("slowmode_ms", "не больше 6 часов")}

      true ->
        {:ok,
         [
           topic: String.slice(topic, 0, Forum.topic_limit(attrs.kind)),
           nsfw: nsfw,
           slowmode_ms: slowmode_ms,
           user_limit: user_limit,
           bitrate: bitrate,
           e2ee: e2ee,
           voice_node_id: voice_node,
           voice_connection_limit:
             if(connection_limit == 0,
               do: Channel.default_voice_connection_limit(),
               else: connection_limit
             ),
           default_auto_archive_minutes: thread_archive,
           default_thread_slowmode_ms: thread_slowmode
         ]}
    end
  end

  # Узел звонков или шифрование меняются (Р341): узел, удалённый раньше, — уже «Автоматически».
  defp check_voice_node(channel, changes) do
    if Keyword.has_key?(changes, :voice_node_id) or Keyword.has_key?(changes, :e2ee) do
      node_id =
        Keyword.get_lazy(changes, :voice_node_id, fn ->
          Kitsulan.Voice.Nodes.known(channel.voice_node_id)
        end)

      case voice_node_error(node_id, Keyword.get(changes, :e2ee, channel.e2ee)) do
        nil -> :ok
        error -> {:error, error}
      end
    else
      :ok
    end
  end

  # Узел звонков канала (Р341): есть такой, а «только зашифрованные звонки» — только у канала с
  # шифрованием.
  defp voice_node_error(0, _e2ee), do: nil

  defp voice_node_error(node_id, e2ee) do
    case Kitsulan.Voice.Nodes.get(node_id) do
      nil ->
        Error.invalid("voice_node", "такого голосового узла нет")

      %{e2ee_only: true, name: name} when not e2ee ->
        Error.invalid("voice_node", "узел «#{name}» принимает только зашифрованные звонки")

      _ ->
        nil
    end
  end

  # Подключений одного человека в голосовом канале (Р369): 1–100.
  defp connection_limit?(limit),
    do: is_integer(limit) and limit in 1..Channel.max_voice_connection_limit()

  defp connection_limit_error,
    do:
      Error.invalid(
        "voice_connection_limit",
        "подключений одного человека — от 1 до #{Channel.max_voice_connection_limit()}, только у голосового канала"
      )

  # Голосовой канал (Ш7, Р261): до 99 человек, битрейт — 0 (по умолчанию инстанса) или в пределах.
  defp voice_limits_error(kind, user_limit, bitrate) do
    seats = Channel.max_users(kind)
    ceiling = Channel.max_bitrate(kind)

    cond do
      user_limit not in 0..seats ->
        Error.invalid("user_limit", "предел — от 0 до #{seats}")

      bitrate != 0 and bitrate not in Kitsulan.Voice.min_bitrate()..ceiling ->
        Error.invalid(
          "bitrate",
          "битрейт — от #{Kitsulan.Voice.min_bitrate()} до #{ceiling} бит/с"
        )

      true ->
        nil
    end
  end

  def update_channel(%State{} = state, actor, channel_id, attrs) do
    with :ok <- require_guild(state, actor, :manage_channels),
         {:ok, channel} <- fetch_channel(state, channel_id),
         {:ok, changes} <- channel_changes(state, actor, channel, attrs),
         :ok <- check_voice_node(channel, changes) do
      update = fn -> channel |> Ecto.Changeset.change(changes) |> Repo.update!() end
      kind = changes[:kind]

      # Новостной стал текстовым — подписки на него уходят той же транзакцией (Р359); вид сменился — и
      # вид его публичных веток (Р360).
      updated =
        if kind in [:text, :news] do
          {:ok, updated} =
            Repo.transaction(fn ->
              if kind == :text, do: Kitsulan.News.drop_followers!(channel.id)
              Kitsulan.Threads.retype!(channel.id, kind)
              update.()
            end)

          updated
        else
          update.()
        end

      updated = %{updated | overwrites: channel.overwrites}
      state = put_in(state.channels[channel.id], updated)
      {state, retyped} = Kitsulan.Threads.Commands.retyped(state, channel.id, kind)
      # Новый родитель — новые унаследованные права (Р34).
      extra = if Keyword.has_key?(changes, :parent_id), do: [:permissions_changed], else: []
      {:ok, updated, state, [{:channel_updated, updated} | retyped] ++ extra}
    end
  end

  def delete_channel(%State{} = state, actor, channel_id) do
    with :ok <- require_guild(state, actor, :manage_channels),
         {:ok, channel} <- fetch_channel(state, channel_id) do
      # Мягко (REVIEW_db.md § 7.3): сообщения канала стирает порциями уборка.
      # Дочерние каналы и инвайты отвязываются сразу — как делал бы внешний ключ.
      Repo.transaction(fn ->
        Repo.update_all(from(c in Channel, where: c.id == ^channel.id),
          set: [deleted_at: DateTime.utc_now()]
        )

        Repo.update_all(from(c in Channel, where: c.parent_id == ^channel.id),
          set: [parent_id: nil]
        )

        Repo.update_all(from(i in Invite, where: i.channel_id == ^channel.id),
          set: [channel_id: nil]
        )

        # Подписки на канал и подписки самого канала (Р359).
        Kitsulan.News.drop_channel!(channel.id)
        Repo.delete_all(from h in "incoming_webhooks", where: h.channel_id == ^channel.id)
      end)

      channels =
        state.channels
        |> Map.delete(channel.id)
        |> Map.new(fn {id, c} ->
          {id, if(c.parent_id == channel.id, do: %{c | parent_id: nil}, else: c)}
        end)

      {guild, guild_events} = release_channel_refs(state.guild, channel.id)

      {:ok, :deleted, %{state | channels: channels, guild: guild},
       [{:channel_deleted, channel.id}] ++ guild_events}
    end
  end

  # Удалён системный или AFK-канал (Р364): место в настройках сообщества освобождается.
  defp release_channel_refs(guild, channel_id) do
    refs = [system_channel_id: guild.system_channel_id, afk_channel_id: guild.afk_channel_id]

    case for({key, ^channel_id} <- refs, do: {key, nil}) do
      [] ->
        {guild, []}

      changes ->
        guild = guild |> Ecto.Changeset.change(changes) |> Repo.update!()
        {guild, [{:guild_updated, guild}]}
    end
  end

  def set_overwrite(%State{} = state, actor, channel_id, overwrite) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, channel} <- fetch_channel(state, channel_id),
         :ok <- check_overwrite_target(state, overwrite),
         :ok <- within_own(state, actor, overwrite.allow ||| overwrite.deny),
         row = overwrite_row(channel.id, overwrite),
         overwrites = [
           row | Enum.reject(channel.overwrites, &same_target?(&1, row.target, row.target_id))
         ],
         :ok <- check_bot_overwrites(state, actor, channel.overwrites, overwrites, channel.id),
         :ok <- check_feedback(state, actor, channel, overwrites) do
      Repo.insert!(row,
        on_conflict: [set: [allow: row.allow, deny: row.deny]],
        conflict_target: [:channel_id, :target, :target_id]
      )

      replace_channel_overwrites(state, channel, overwrites)
    end
  end

  def delete_overwrite(%State{} = state, actor, channel_id, target, target_id) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, channel} <- fetch_channel(state, channel_id),
         overwrites = Enum.reject(channel.overwrites, &same_target?(&1, target, target_id)),
         :ok <- check_bot_overwrites(state, actor, channel.overwrites, overwrites, channel.id),
         :ok <- check_feedback(state, actor, channel, overwrites) do
      Repo.delete_all(
        from o in Overwrite,
          where: o.channel_id == ^channel.id and o.target == ^target and o.target_id == ^target_id
      )

      replace_channel_overwrites(state, channel, overwrites)
    end
  end

  @doc """
  Заменить переопределения канала целиком. Права «не больше своих» проверяются
  только у тех целей, чьё переопределение меняется.
  """
  def replace_overwrites(%State{} = state, actor, channel_id, overwrites) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, channel} <- fetch_channel(state, channel_id),
         :ok <- check_overwrites(state, actor, channel.overwrites, overwrites, channel.id),
         :ok <- check_feedback(state, actor, channel, overwrites) do
      rows = Enum.map(overwrites, &overwrite_row(channel.id, &1))

      Repo.transaction(fn ->
        Repo.delete_all(from o in Overwrite, where: o.channel_id == ^channel.id)
        Enum.each(rows, &Repo.insert!/1)
      end)

      replace_channel_overwrites(state, channel, rows)
    end
  end

  @doc """
  Перестановка каналов одной записью. Перемещения применяются по порядку к
  спискам родителей; каналы вне запроса, в том числе невидимые пользователю,
  сохраняют порядок между собой. Затем места в затронутых родителях
  нумеруются заново.
  """
  def reorder_channels(%State{} = state, actor, placements) do
    with :ok <- require_guild(state, actor, :manage_channels),
         {:ok, orders} <- apply_placements(state, channel_orders(state), placements) do
      changed =
        for {parent_id, ids} <- orders,
            {id, position} <- Enum.with_index(ids),
            channel = state.channels[id],
            channel.parent_id != parent_id or channel.position != position,
            do: %{channel | parent_id: parent_id, position: position}

      Repo.transaction(fn ->
        for channel <- changed do
          Repo.update_all(from(c in Channel, where: c.id == ^channel.id),
            set: [parent_id: channel.parent_id, position: channel.position]
          )
        end
      end)

      moved_parent? = Enum.any?(changed, &(&1.parent_id != state.channels[&1.id].parent_id))
      state = Enum.reduce(changed, state, &put_in(&2.channels[&1.id], &1))
      events = Enum.map(changed, &{:channel_updated, &1})
      extra = if moved_parent?, do: [:permissions_changed], else: []
      {:ok, changed, state, events ++ extra}
    end
  end

  # Родитель → каналы по порядку (позиция, затем id).
  defp channel_orders(state) do
    state.channels
    |> Map.values()
    |> Enum.sort_by(&{&1.position, &1.id})
    |> Enum.group_by(& &1.parent_id, & &1.id)
  end

  defp apply_placements(state, orders, placements) do
    Enum.reduce_while(placements, {:ok, orders}, fn placement, {:ok, orders} ->
      case apply_placement(state, orders, placement) do
        {:ok, orders} -> {:cont, {:ok, orders}}
        error -> {:halt, error}
      end
    end)
  end

  defp apply_placement(state, orders, %{channel_id: id, parent_id: parent_id, after_id: after_id}) do
    with {:ok, channel} <- fetch_channel(state, id),
         :ok <- check_parent(state, channel.kind, parent_id) do
      orders = Map.new(orders, fn {parent, ids} -> {parent, List.delete(ids, id)} end)
      siblings = Map.get(orders, parent_id, [])

      index =
        cond do
          after_id == nil -> 0
          after_id == id -> nil
          true -> with i when i != nil <- Enum.find_index(siblings, &(&1 == after_id)), do: i + 1
        end

      if index == nil,
        do: {:error, Error.invalid("placements.after_id", "соседа нет в этом родителе")},
        else: {:ok, Map.put(orders, parent_id, List.insert_at(siblings, index, id))}
    end
  end

  # --- Роли ---

  @doc """
  Перестановка ролей одной записью: перечисленные роли занимают свои же места
  в новом порядке, остальные не двигаются. Двигать можно только роли ниже
  своей высшей.
  """
  def reorder_roles(%State{} = state, actor, role_ids) do
    with :ok <- require_guild(state, actor, :manage_roles),
         :ok <- check_role_list(state, role_ids) do
      slots = role_ids |> Enum.map(&state.roles[&1].position) |> Enum.sort()

      changed =
        for {id, position} <- Enum.zip(role_ids, slots),
            role = state.roles[id],
            role.position != position,
            do: {role, position}

      if Enum.all?(changed, fn {role, position} ->
           (is_nil(role.bot_id) or require_guild(state, actor, :manage_guild) == :ok) and
             Permissions.above_role?(state, actor, role.position) and
             Permissions.above_role?(state, actor, position)
         end) do
        Repo.transaction(fn ->
          for {role, position} <- changed do
            Repo.update_all(from(r in Role, where: r.id == ^role.id), set: [position: position])
          end
        end)

        updated = Enum.map(changed, fn {role, position} -> %{role | position: position} end)
        state = Enum.reduce(updated, state, &put_in(&2.roles[&1.id], &1))
        events = Enum.map(updated, &{:role_updated, &1})
        extra = if updated == [], do: [], else: [:permissions_changed]
        {:ok, updated, state, events ++ extra}
      else
        {:error, Error.new(:permission_denied, "роль выше вашей высшей роли")}
      end
    end
  end

  # Порядок групп не участвует в проверках прав. Сброс общий, в том числе для
  # ролей, у которых с тех пор убрали выделение.
  def set_role_hoist_positions(%State{} = state, actor, positions) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, pairs} <- hoist_positions(state, actor, positions) do
      {:ok, updated} =
        Repo.transaction(fn ->
          for {id, position} <- pairs,
              role = state.roles[id],
              role.hoist_position != position do
            role |> Ecto.Changeset.change(hoist_position: position) |> Repo.update!()
          end
        end)

      state = Enum.reduce(updated, state, &put_in(&2.roles[&1.id], &1))
      {:ok, updated, state, Enum.map(updated, &{:role_updated, &1})}
    end
  end

  defp hoist_positions(state, _actor, :reset),
    do: {:ok, for({id, role} <- state.roles, role.hoist_position != nil, do: {id, nil})}

  defp hoist_positions(state, actor, pairs) do
    with :ok <- check_role_list(state, Enum.map(pairs, &elem(&1, 0))) do
      cond do
        Enum.any?(pairs, fn {_, pos} -> pos not in 1..@max_roles end) ->
          {:error, Error.invalid("hoist_position", "позиция вне диапазона")}

        Enum.any?(pairs, fn {id, _} ->
          not Permissions.above_role?(state, actor, state.roles[id].position)
        end) ->
          {:error, Error.new(:permission_denied, "роль выше вашей высшей роли")}

        true ->
          {:ok, pairs}
      end
    end
  end

  defp check_role_list(state, role_ids) do
    cond do
      Enum.uniq(role_ids) != role_ids ->
        {:error, Error.invalid("role_ids", "роль дважды")}

      Enum.any?(role_ids, &(not Map.has_key?(state.roles, &1) or &1 == state.guild.id)) ->
        {:error, Error.invalid("role_ids", "нет такой роли")}

      true ->
        :ok
    end
  end

  def create_role(%State{} = state, actor, attrs) do
    with :ok <- require_guild(state, actor, :manage_roles),
         :ok <- below_limit(map_size(state.roles), @max_roles, :role_limit),
         {:ok, name} <- check_name(attrs.name, "name", 100),
         :ok <- within_own(state, actor, attrs.permissions) do
      insert_role(state, name, attrs.color, attrs.permissions, nil)
    end
  end

  def put_bot_role(state, actor, bot, permissions) do
    old = Enum.find(Map.values(state.roles), &(&1.bot_id == bot.bot_id))

    with :ok <- require_guild(state, actor, :manage_guild),
         :ok <- require_guild(state, actor, :manage_roles),
         :ok <- within_own(state, actor, permissions ||| if(old, do: old.permissions, else: 0)),
         :ok <- manageable_role(state, actor, old || %{position: 0}) do
      if old do
        updated = old |> Ecto.Changeset.change(permissions: permissions) |> Repo.update!()

        {:ok, updated, put_in(state.roles[updated.id], updated),
         [{:role_updated, updated}, :permissions_changed]}
      else
        with :ok <- below_limit(map_size(state.roles), @max_roles, :role_limit) do
          insert_role(state, bot.name, 0, permissions, bot.bot_id)
        end
      end
    end
  end

  defp insert_role(state, name, color, permissions, bot_id) do
    # Новая роль — сразу над @everyone, остальные сдвигаются вверх.
    Repo.update_all(
      from(r in Role, where: r.guild_id == ^state.guild.id and r.position >= 1),
      inc: [position: 1]
    )

    role =
      Repo.insert!(%Role{
        id: Snowflake.next_id(),
        guild_id: state.guild.id,
        name: name,
        bot_id: bot_id,
        color: color,
        position: 1,
        permissions: Permissions.known(permissions)
      })

    roles =
      state.roles
      |> Map.new(fn {id, r} ->
        {id, if(r.position >= 1, do: %{r | position: r.position + 1}, else: r)}
      end)
      |> Map.put(role.id, role)

    {:ok, role, %{state | roles: roles}, [{:role_created, role}]}
  end

  def update_role(%State{} = state, actor, role_id, attrs) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, role} <- fetch_role(state, role_id),
         :ok <- manageable_role(state, actor, role),
         :ok <- ordinary_role(role),
         {:ok, changes} <- role_changes(state, actor, role, attrs) do
      {position, changes} = Keyword.pop(changes, :position)
      state = if position, do: move_role(state, role, position), else: state
      role = Map.fetch!(state.roles, role.id)
      updated = role |> Ecto.Changeset.change(changes) |> Repo.update!()
      Files.release_profile_images!(released_icons(role, updated, attrs))

      extra =
        if position || Keyword.has_key?(changes, :permissions),
          do: [:permissions_changed],
          else: []

      {:ok, updated, put_in(state.roles[updated.id], updated), [{:role_updated, updated} | extra]}
    end
  end

  def delete_role(%State{} = state, actor, role_id) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, role} <- fetch_role(state, role_id),
         :ok <- not_everyone(state, role),
         :ok <- manageable_role(state, actor, role) do
      with :ok <- ordinary_role(role), do: remove_role(state, role)
    end
  end

  defp ordinary_role(%Role{bot_id: nil}), do: :ok

  defp ordinary_role(_),
    do: {:error, Error.invalid("role_id", "Роль управляется установкой бота")}

  def remove_bot_role(state, actor, %Role{bot_id: bot_id} = role) when is_integer(bot_id) do
    with :ok <- require_guild(state, actor, :manage_guild),
         :ok <- require_guild(state, actor, :manage_roles),
         :ok <- manageable_role(state, actor, role) do
      remove_role(state, role)
    end
  end

  defp remove_role(state, role) do
    Repo.delete!(role)
    Files.release_profile_images!(List.wrap(role.icon_blake3))

    Repo.update_all(
      from(r in Role, where: r.guild_id == ^state.guild.id and r.position > ^role.position),
      inc: [position: -1]
    )

    roles =
      state.roles
      |> Map.delete(role.id)
      |> Map.new(fn {id, r} ->
        {id, if(r.position > role.position, do: %{r | position: r.position - 1}, else: r)}
      end)

    members =
      Map.new(state.members, fn {id, m} ->
        {id, %{m | role_ids: List.delete(m.role_ids, role.id)}}
      end)

    # Переопределения роли база удалила каскадом (Р311) — и в памяти их больше нет.
    touched =
      for {_id, channel} <- state.channels,
          Enum.any?(channel.overwrites, &same_target?(&1, :role, role.id)),
          do: %{
            channel
            | overwrites: Enum.reject(channel.overwrites, &same_target?(&1, :role, role.id))
          }

    channels = Enum.reduce(touched, state.channels, &Map.put(&2, &1.id, &1))

    {:ok, :deleted, %{state | roles: roles, members: members, channels: channels},
     [{:role_deleted, role.id}] ++
       Enum.map(touched, &{:channel_updated, &1}) ++ [:permissions_changed]}
  end

  # --- Участники ---

  def may_change_profile(state, actor, user_id) do
    with :ok <- profile_permission(state, actor, user_id), do: {:ok, :ok, state, []}
  end

  defp profile_permission(state, actor, user_id) do
    with :ok <- require_guild(state, actor, :change_profile) do
      if actor == user_id,
        do: :ok,
        else: {:error, Error.new(:permission_denied, "можно менять только свой профиль")}
    end
  end

  defp profile_changes(_state, _actor, _member, nil), do: {:ok, []}

  defp profile_changes(state, actor, member, patch) do
    with :ok <- profile_permission(state, actor, member.user_id),
         do: MemberProfile.changes(member, patch)
  end

  defp mention_changes(_, _, nil), do: {:ok, []}

  defp mention_changes(actor, actor, value) do
    with :ok <- Kitsulan.Identity.ProfileDetails.validate_mentions(value),
         do: {:ok, [mention_flags: value]}
  end

  defp mention_changes(_, _, _),
    do: {:error, Error.new(:permission_denied, "можно менять только свои настройки упоминаний")}

  def update_member(%State{} = state, actor, user_id, attrs) do
    with :ok <- require_member(state, actor),
         {:ok, member} <- fetch_member(state, user_id),
         {:ok, mentions} <- mention_changes(actor, user_id, attrs[:mention_flags]),
         {:ok, profile} <- profile_changes(state, actor, member, attrs[:profile]),
         {:ok, nickname} <- nickname_change(state, actor, member, attrs.nickname),
         {:ok, role_ids} <- roles_change(state, actor, member, attrs),
         {:ok, voice} <- voice_moderation(state, actor, member, attrs),
         {:ok, timeout} <- timeout_change(state, actor, member, attrs) do
      {:ok, version} =
        Repo.transaction(fn ->
          # Участие — строка потока аккаунта того, кого меняют (Р87).
          version = Account.bump!(member.user_id)

          case timeout do
            :keep ->
              :ok

            0 ->
              Timeouts.delete!(member.guild_id, member.user_id)

            until ->
              Timeouts.put!(member.guild_id, member.user_id, until, attrs[:timeout_reason], actor)
          end

          # Роль делает временное участие постоянным (паритет 2.2), как у Fluxer.
          permanent = if member.temporary and role_ids != [], do: [temporary: false], else: []

          Repo.update_all(member_query(member),
            set:
              [nickname: nickname, version: version] ++ voice ++ permanent ++ mentions ++ profile
          )

          Files.release_profile_images!(MemberProfile.replaced(member, profile))

          if role_ids != member.role_ids do
            Repo.delete_all(
              from mr in "member_roles",
                where: mr.guild_id == ^member.guild_id and mr.user_id == ^member.user_id
            )

            Repo.insert_all(
              "member_roles",
              Enum.map(
                role_ids,
                &%{guild_id: member.guild_id, user_id: member.user_id, role_id: &1}
              )
            )
          end

          version
        end)

      updated =
        struct(
          %{member | nickname: nickname, role_ids: role_ids, version: version},
          voice ++
            mentions ++ Keyword.take(profile, [:avatar_blake3, :banner_blake3, :profile_flags])
        )

      updated =
        if timeout == :keep, do: updated, else: %{updated | timeout_until_ms: timeout}

      updated = if role_ids != [], do: %{updated | temporary: false}, else: updated

      extra = if role_ids != member.role_ids, do: [:permissions_changed], else: []

      {:ok, updated, put_in(state.members[user_id], updated),
       [{:member_updated, updated} | extra] ++ [{:account_version, user_id, version}]}
    end
  end

  # Заглушить и оглушить во всём сообществе (Ш7, Р256, Р259): `mute_members` и `deafen_members`.
  defp voice_moderation(state, actor, member, attrs) do
    mask = Permissions.in_guild(state, actor)

    Enum.reduce_while([voice_mute: :mute_members, voice_deaf: :deafen_members], {:ok, []}, fn
      {field, permission}, {:ok, changes} ->
        case Map.get(attrs, field) do
          nil ->
            {:cont, {:ok, changes}}

          value when value == :erlang.map_get(field, member) ->
            {:cont, {:ok, changes}}

          value ->
            if Permissions.has?(mask, permission),
              do: {:cont, {:ok, [{field, value} | changes]}},
              else: {:halt, {:error, Error.new(:permission_denied, "нет права #{permission}")}}
        end
    end)
  end

  # Тайм-аут (паритет 2.2): `moderate_members`, выше по ролям; не себе, не владельцу и не администратору;
  # не дальше 365 дней. 0 или прошедший момент — снять. Итог: `:keep`, 0 (снять) или до какого момента.
  defp timeout_change(state, actor, member, attrs) do
    case Map.get(attrs, :timeout_until_ms) do
      nil ->
        {:ok, :keep}

      until ->
        now = System.os_time(:millisecond)
        until = if until <= now, do: 0, else: until
        current = Timeouts.live(member)

        cond do
          until == current ->
            {:ok, :keep}

          not Permissions.has?(Permissions.in_guild(state, actor), :moderate_members) ->
            {:error, Error.new(:permission_denied, "нет права moderate_members")}

          Permissions.in_guild(state, member.user_id) |> Permissions.has?(:administrator) ->
            {:error, Error.new(:permission_denied, "администратору тайм-аут не ставят")}

          until > now + Timeouts.max_ms() ->
            {:error,
             Error.invalid("timeout_until_ms", "тайм-аут — не дальше 365 дней",
               reason: :out_of_range
             )}

          true ->
            with :ok <- outranks(state, actor, member.user_id), do: {:ok, until}
        end
    end
  end

  @doc """
  Тайм-аут истёк (`Kitsulan.Guilds.Expiry`): строка уходит, если срок и правда вышел; участнику —
  `member_updated` без тайм-аута. Поставленный заново — остаётся.
  """
  def expire_timeout(%State{} = state, user_id) do
    Timeouts.delete_expired!(state.guild.id, user_id)

    case Map.fetch(state.members, user_id) do
      {:ok, %{timeout_until_ms: until} = member} when until != 0 ->
        if Timeouts.active?(until) do
          {:ok, :kept, state, []}
        else
          updated = %{member | timeout_until_ms: 0}
          {:ok, :expired, put_in(state.members[user_id], updated), [{:member_updated, updated}]}
        end

      _ ->
        {:ok, :expired, state, []}
    end
  end

  @doc """
  Временный участник (паритет 2.2) ушёл из сети: подключённых сессий нет — участие удаляется, как при выходе.
  Сессия есть (невидимка, другой узел ещё не узнал) или участие уже постоянное — остаётся.
  """
  def remove_temporary(%State{} = state, user_id) do
    case Map.fetch(state.members, user_id) do
      {:ok, %{temporary: true} = member} ->
        if Kitsulan.Presence.connected?(user_id) do
          {:ok, :kept, state, []}
        else
          Repo.delete_all(member_query(member))
          {:ok, :removed, remove_member(state, user_id), [{:member_removed, user_id}]}
        end

      _ ->
        {:ok, :kept, state, []}
    end
  end

  # Временный инвайт — только с подключённой сессией (паритет 2.2), как у Fluxer.
  defp temporary_presence(%{temporary: true}, user_id) do
    if Kitsulan.Presence.connected?(user_id),
      do: :ok,
      else:
        {:error,
         Error.new(:failed_precondition, "временный инвайт — только с подключённой сессией",
           reason: :temporary_invite_requires_presence
         )}
  end

  defp temporary_presence(_invite, _user_id), do: :ok

  @doc "Исключить участника; причина — для журнала действий (Р363)."
  def kick_member(%State{} = state, actor, user_id, _reason \\ "") do
    with :ok <- require_guild(state, actor, :kick_members),
         {:ok, member} <- fetch_member(state, user_id),
         :ok <- outranks(state, actor, member.user_id) do
      Repo.delete_all(member_query(member))
      {:ok, :kicked, remove_member(state, user_id), [{:member_removed, user_id}]}
    end
  end

  # Бан на срок и удаление сообщений при бане (паритет 2.2): пределы — как у Fluxer.
  @ban_duration_s 60..(2 * 365 * 24 * 60 * 60)
  @purge_max_s 7 * 24 * 60 * 60

  @doc """
  Бан: участника — с проверкой ранга. `opts` (паритет 2.2): `duration_s` — бан на срок (0 — бессрочный),
  `delete_message_s` — удалить сообщения забаненного за последние секунды (в фоне, `Kitsulan.Messages.Purges`).
  """
  def ban_member(%State{} = state, actor, user_id, reason, opts \\ %{}) do
    duration_s = Map.get(opts, :duration_s, 0)
    delete_s = Map.get(opts, :delete_message_s, 0)

    with :ok <- require_guild(state, actor, :ban_members),
         :ok <- ban_limits(duration_s, delete_s),
         :ok <-
           if(Map.has_key?(state.members, user_id),
             do: outranks(state, actor, user_id),
             else: :ok
           ),
         :ok <-
           if(Repo.get(User, user_id),
             do: :ok,
             else: {:error, Error.new(:not_found, "пользователь не найден")}
           ) do
      expires_ms = if duration_s > 0, do: System.os_time(:millisecond) + duration_s * 1000
      expires_at = expires_ms && DateTime.from_unix!(expires_ms * 1000, :microsecond)

      Repo.transaction(fn ->
        Repo.insert!(
          %Ban{
            guild_id: state.guild.id,
            user_id: user_id,
            reason: String.slice(reason, 0, 512),
            banned_by_id: actor,
            expires_at: expires_at
          },
          on_conflict: [
            set: [
              reason: String.slice(reason, 0, 512),
              banned_by_id: actor,
              expires_at: expires_at
            ]
          ],
          conflict_target: [:guild_id, :user_id]
        )

        Kitsulan.Guilds.Visit.remove(state.guild.id, user_id)

        if delete_s > 0,
          do: Kitsulan.Messages.Purges.enqueue!(state.guild.id, user_id, delete_s, actor)

        Repo.delete_all(
          from m in Member, where: m.guild_id == ^state.guild.id and m.user_id == ^user_id
        )
      end)

      removed =
        if Map.has_key?(state.members, user_id), do: [{:member_removed, user_id}], else: []

      state = %{remove_member(state, user_id) | bans: Map.put(state.bans, user_id, expires_ms)}
      if delete_s > 0, do: Kitsulan.Messages.Purges.kick()
      {:ok, :banned, state, removed ++ [{:ban_added, user_id}]}
    end
  end

  defp ban_limits(duration_s, delete_s) do
    cond do
      duration_s != 0 and duration_s not in @ban_duration_s ->
        {:error,
         Error.invalid("duration_s", "срок бана — от минуты до двух лет",
           reason: :out_of_range,
           params: %{min: @ban_duration_s.first, max: @ban_duration_s.last}
         )}

      delete_s > @purge_max_s ->
        {:error,
         Error.invalid("delete_message_s", "удалить можно сообщения не старше 7 дней",
           reason: :out_of_range,
           params: %{max: @purge_max_s}
         )}

      true ->
        :ok
    end
  end

  @doc """
  Бан на срок истёк (`Kitsulan.Guilds.Expiry`): строка уходит, если срок и правда вышел; модераторам —
  `ban_removed`. Бан, поставленный заново, остаётся.
  """
  def expire_ban(%State{} = state, user_id) do
    {gone, _} =
      Repo.delete_all(
        from b in Ban,
          where: b.guild_id == ^state.guild.id and b.user_id == ^user_id,
          where: not is_nil(b.expires_at) and b.expires_at <= ^DateTime.utc_now()
      )

    # Решает база: бан, поставленный заново, сдвинул срок — под условие удаления он не попал.
    if gone > 0,
      do:
        {:ok, :expired, %{state | bans: Map.delete(state.bans, user_id)},
         [{:ban_removed, user_id}]},
      else: {:ok, :kept, state, []}
  end

  def unban_member(%State{} = state, actor, user_id) do
    with :ok <- require_guild(state, actor, :ban_members) do
      Repo.delete_all(
        from b in Ban, where: b.guild_id == ^state.guild.id and b.user_id == ^user_id
      )

      {:ok, :unbanned, %{state | bans: Map.delete(state.bans, user_id)},
       [{:ban_removed, user_id}]}
    end
  end

  # Страница участников (Р76): хватает любого из прав модерации.
  @member_admin [
    :manage_guild,
    :manage_roles,
    :manage_nicknames,
    :kick_members,
    :ban_members,
    :moderate_members
  ]

  @doc "Можно ли участнику искать по участникам гильдии — без записи."
  def check_member_search(%State{} = state, actor) do
    with :ok <- require_member(state, actor) do
      mask = Permissions.in_guild(state, actor)

      cond do
        Permissions.has?(mask, :manage_guild) ->
          {:ok, :with_sources, state, []}

        Enum.any?(@member_admin, &Permissions.has?(mask, &1)) ->
          {:ok, :without_sources, state, []}

        true ->
          {:error, Error.new(:permission_denied, "нет права управлять участниками")}
      end
    end
  end

  @doc """
  Почему у участника есть или нет прав (Р361) — в сообществе (`channel_id` 0) или в канале. Свои права —
  каждому участнику, чужие — с «Управлять ролями»; канал — видимый спрашивающему, ветка — не канал.
  """
  def explain_permissions(%State{} = state, actor, channel_id, user_id) do
    target = if user_id in [0, actor], do: actor, else: user_id

    with :ok <- require_member(state, actor),
         :ok <- if(target == actor, do: :ok, else: require_guild(state, actor, :manage_roles)),
         {:ok, _member} <- fetch_member(state, target),
         :ok <- explained_channel(state, actor, channel_id) do
      {:ok, Permissions.explain(state, target, if(channel_id == 0, do: nil, else: channel_id)),
       state, []}
    end
  end

  defp explained_channel(_state, _actor, 0), do: :ok

  defp explained_channel(state, actor, channel_id) do
    if Map.has_key?(state.channels, channel_id) and
         Permissions.has?(Permissions.in_channel(state, actor, channel_id), :view_channel),
       do: :ok,
       else: {:error, Error.new(:not_found, "канал не найден")}
  end

  def list_bans(%State{} = state, actor) do
    with :ok <- require_guild(state, actor, :ban_members) do
      bans =
        Repo.all(
          from b in Ban,
            where: b.guild_id == ^state.guild.id,
            where: is_nil(b.expires_at) or b.expires_at > ^DateTime.utc_now(),
            order_by: [desc: b.inserted_at]
        )

      user_ids =
        bans
        |> Enum.flat_map(&[&1.user_id, &1.banned_by_id])
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      users = Repo.all(from u in User, where: u.id in ^user_ids)
      {:ok, %{bans: bans, users: users}, state, []}
    end
  end

  # --- Инвайты и вступление ---

  def create_invite(
        %State{} = state,
        actor,
        channel_id,
        expires_in_s,
        max_uses,
        temporary \\ false
      ) do
    with :ok <- invite_permission(state, actor, channel_id) do
      invite =
        Repo.insert!(%Invite{
          code: Secret.code(),
          guild_id: state.guild.id,
          channel_id: if(channel_id > 0, do: channel_id),
          inviter_id: actor,
          expires_at:
            if(expires_in_s > 0, do: DateTime.add(DateTime.utc_now(), expires_in_s, :second)),
          max_uses: max_uses,
          temporary: temporary
        })

      {:ok, invite, state, []}
    end
  end

  @doc "Действующие инвайты гильдии (`channel_id` 0) или канала — новые первыми."
  def list_invites(%State{} = state, actor, channel_id) do
    with :ok <- list_invites_permission(state, actor, channel_id) do
      now = DateTime.utc_now()

      invites =
        from(i in Invite,
          where: i.guild_id == ^state.guild.id and not i.vanity,
          order_by: [desc: i.inserted_at]
        )
        |> then(&if(channel_id > 0, do: where(&1, [i], i.channel_id == ^channel_id), else: &1))
        |> Repo.all()
        |> Enum.filter(&usable?(&1, now))

      inviter_ids = invites |> Enum.map(& &1.inviter_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
      users = Repo.all(from u in User, where: u.id in ^inviter_ids)
      {:ok, %{invites: invites, users: users}, state, []}
    end
  end

  defp list_invites_permission(state, actor, 0), do: require_guild(state, actor, :manage_guild)

  defp list_invites_permission(state, actor, channel_id) do
    with :ok <- require_member(state, actor),
         {:ok, _channel} <- fetch_channel(state, channel_id) do
      if Permissions.has?(Permissions.in_channel(state, actor, channel_id), :manage_channels),
        do: :ok,
        else: {:error, Error.new(:permission_denied, "нет права manage_channels в канале")}
    end
  end

  @doc """
  Отозвать инвайт: автор, `manage_guild` или `manage_channels` в канале инвайта. Свой адрес сообщества так
  не отзывается — только `set_vanity/3`.
  """
  def revoke_invite(%State{} = state, actor, code) do
    with :ok <- require_member(state, actor),
         %Invite{guild_id: guild_id, vanity: false} = invite when guild_id == state.guild.id <-
           Repo.get(Invite, Secret.canonical_code(code)) do
      channel_ok? =
        invite.channel_id != nil and Map.has_key?(state.channels, invite.channel_id) and
          Permissions.has?(
            Permissions.in_channel(state, actor, invite.channel_id),
            :manage_channels
          )

      if invite.inviter_id == actor or channel_ok? or
           Permissions.has?(Permissions.in_guild(state, actor), :manage_guild) do
        Repo.delete!(invite)
        {:ok, :revoked, state, []}
      else
        {:error, Error.new(:permission_denied, "отозвать может автор или manage_guild")}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, invalid_invite()}
    end
  end

  @doc "Инвайт и вид гильдии до вступления: без проверки прав."
  def preview(%State{} = state, code) do
    with {:ok, invite} <- usable_invite(state, code) do
      channel = invite.channel_id && state.channels[invite.channel_id]

      preview = %{
        invite: invite,
        guild: state.guild,
        member_count: map_size(state.members),
        online_count: MapSet.size(state.online),
        channel_kind: channel && channel.kind,
        inviter: invite.inviter_id && Repo.get(User, invite.inviter_id)
      }

      {:ok, preview, state, []}
    end
  end

  def join_by_invite(%State{} = state, user_id, code) do
    cond do
      Map.has_key?(state.members, user_id) ->
        {:ok, state.guild, state, []}

      State.banned?(state, user_id) ->
        {:error, Error.new(:permission_denied, "вы забанены в этой гильдии")}

      true ->
        with {:ok, invite} <- usable_invite(state, code),
             :ok <- invites_open(state),
             :ok <- guild_count_ok(user_id),
             :ok <- temporary_presence(invite, user_id) do
          admit(state, user_id, invite)
        end
    end
  end

  @doc "Свой адрес сообщества (Р364) и сколько раз по нему вступили; `manage_guild`."
  def vanity(%State{} = state, actor) do
    with :ok <- require_guild(state, actor, :manage_guild) do
      code = state.guild.vanity_code

      uses =
        code && Repo.one(from i in Invite, where: i.code == ^code and i.vanity, select: i.uses)

      {:ok, %{code: code, uses: uses || 0}, state, []}
    end
  end

  @doc """
  Задать или убрать (пусто) свой адрес сообщества (Р364, `Kitsulan.Guilds.Vanity`); `manage_guild`. Новый
  адрес заменяет прежний: прежний инвайт удаляется, счёт вступлений — заново. Код один на инстанс —
  первичный ключ инвайтов: занят — `ERROR_REASON_VANITY_CODE_TAKEN`. Журнал действий ведёт транзакцию
  команды, отказ её откатывает.
  """
  def set_vanity(%State{} = state, actor, code) do
    with :ok <- require_guild(state, actor, :manage_guild),
         {:ok, code} <- Vanity.check(code) do
      if code == state.guild.vanity_code do
        {:ok, state.guild, state, []}
      else
        Repo.delete_all(from i in Invite, where: i.guild_id == ^state.guild.id and i.vanity)

        with :ok <- claim_vanity(state.guild.id, code) do
          guild = state.guild |> Ecto.Changeset.change(vanity_code: code) |> Repo.update!()
          {:ok, guild, %{state | guild: guild}, [{:guild_updated, guild}]}
        end
      end
    end
  end

  defp claim_vanity(_guild_id, nil), do: :ok

  defp claim_vanity(guild_id, code) do
    %Invite{code: code, guild_id: guild_id, vanity: true}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:code, name: :guild_invites_pkey)
    |> Repo.insert()
    |> case do
      {:ok, _invite} -> :ok
      {:error, _changeset} -> {:error, Vanity.taken()}
    end
  end

  @doc """
  Вступление с главной инстанса без инвайта (Ш5.4а, Р114). Что сообщество
  закреплено на главной, проверил вызывающий; здесь — согласие сообщества,
  бан, пауза инвайтов и предел сообществ человека.
  """
  def join_from_home(%State{} = state, user_id), do: join_listed(state, user_id, :home)

  def join_from_directory(%State{guild: g} = state, user_id, request) do
    cond do
      not Kitsulan.Guilds.Directory.published?(g.id, request.version) ->
        {:error, Error.new(:not_found, "Карточка недоступна")}

      (g.nsfw and not request.accept_nsfw) or
          (g.content_warning and not request.accept_content_warning) ->
        {:error, Error.invalid("warning", "Подтвердите предупреждение перед вступлением")}

      true ->
        join_listed(state, user_id, :directory)
    end
  end

  # В JoinGuildFromHome нет полей для подтверждения предупреждений.
  defp home_entry?(guild),
    do: guild.join_from_home and not guild.nsfw and not guild.content_warning

  defp join_listed(state, user_id, source) do
    cond do
      Map.has_key?(state.members, user_id) ->
        {:ok, state.guild, state, []}

      State.banned?(state, user_id) ->
        {:error, Error.new(:permission_denied, "вы забанены в этой гильдии")}

      source == :home and not home_entry?(state.guild) ->
        {:error, Error.new(:permission_denied, "вход с главной инстанса недоступен")}

      true ->
        with :ok <- invites_open(state),
             :ok <- guild_count_ok(user_id),
             do: admit(state, user_id, source)
    end
  end

  @doc "Карточка главной (Ш5.4а): сообщество, участники, в сети, вступил ли сам, можно ли с главной."
  def home_card(%State{} = state, user_id) do
    guild = state.guild

    card = %{
      guild: guild,
      member_count: map_size(state.members),
      online_count: MapSet.size(state.online),
      member: Map.has_key?(state.members, user_id),
      joinable:
        home_entry?(guild) and not guild.invites_paused and
          not State.banned?(state, user_id)
    }

    {:ok, card, state, []}
  end

  # Новый участник и трата приглашения — одна транзакция.
  defp admit(state, user_id, source) do
    {member, notice} =
      Repo.transaction(fn ->
        Kitsulan.Guilds.Visit.remove(state.guild.id, user_id)
        if source not in [:home, :directory], do: spend_invite!(source)
        member = insert_member!(state.guild.id, user_id, source)
        {member, MessageCommands.join_notice(put_in(state.members[user_id], member), user_id)}
      end)
      |> elem(1)

    {:ok, state.guild, put_in(state.members[user_id], member),
     [
       {:member_added, member, Repo.get!(User, user_id)},
       {:account_version, user_id, member.version}
     ] ++ notice}
  end

  @doc """
  Регистрация по инвайту гильдии (Р28): учётная запись, трата инвайта и
  членство — одна транзакция. `account_multi` строит `Kitsulan.Registration`.
  """
  def register_with_invite(%State{} = state, code, %Ecto.Multi{} = account_multi) do
    with {:ok, invite} <- usable_invite(state, code),
         :ok <- invites_open(state) do
      account_multi
      |> Ecto.Multi.run(:invite, fn _repo, _ -> {:ok, spend_invite!(invite)} end)
      |> Ecto.Multi.run(:member, fn _repo, %{user: user} ->
        {:ok, insert_member!(state.guild.id, user.id, invite)}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{member: member, user: user} = steps} ->
          state = put_in(state.members[member.user_id], member)

          {:ok, steps, state,
           [{:member_added, member, user}, {:account_version, user.id, member.version}] ++
             MessageCommands.join_notice(state, user.id)}

        {:error, step, reason, _} ->
          {:error, Kitsulan.Identity.account_error(step, reason)}
      end
    end
  end

  @doc "Выход (офлайн-действие, Р23): вступил снова позже выхода — не применяется."
  def leave_guild(%State{} = state, user_id, issued_at_ms, delete_messages) do
    case Map.fetch(state.members, user_id) do
      :error ->
        {:ok, true, state, []}

      {:ok, member} ->
        cond do
          Permissions.owner?(state, user_id) ->
            {:error, Error.new(:permission_denied, "владелец не может выйти — удалите гильдию")}

          DateTime.to_unix(member.joined_at, :millisecond) >
              Kitsulan.OfflineAction.issued_at(issued_at_ms) ->
            {:ok, false, state, []}

          true ->
            {:ok, _} =
              Repo.transaction(fn ->
                if delete_messages,
                  do: Kitsulan.Messages.Bulk.snapshot!(user_id, %{guilds: [state.guild.id]})

                Repo.delete_all(member_query(member))
              end)

            {:ok, true, remove_member(state, user_id), [{:member_removed, user_id}]}
        end
    end
  end

  # --- Проверки ---

  def authorize_swarm_revoke(state, actor, user) do
    with :ok <- require_member(state, user),
         :ok <- if(actor == user, do: :ok, else: require_guild(state, actor, :administrator)) do
      {:ok, :allowed, state, []}
    end
  end

  defp require_member(state, actor) do
    if Map.has_key?(state.members, actor), do: :ok, else: {:error, hidden()}
  end

  defp require_guild(state, actor, permission) do
    with :ok <- require_member(state, actor) do
      cond do
        Permissions.has?(Permissions.in_guild(state, actor), permission) -> :ok
        Permissions.second_factor_masked?(state, actor, permission) -> {:error, TwoFactor.error()}
        true -> {:error, Error.new(:permission_denied, "нет права #{permission}")}
      end
    end
  end

  defp invite_permission(state, actor, 0), do: require_guild(state, actor, :create_invite)

  defp invite_permission(state, actor, channel_id) do
    with :ok <- require_member(state, actor),
         {:ok, _channel} <- fetch_channel(state, channel_id) do
      if Permissions.has?(Permissions.in_channel(state, actor, channel_id), :create_invite),
        do: :ok,
        else: {:error, Error.new(:permission_denied, "нет права create_invite в канале")}
    end
  end

  defp deny_or_hide(state, actor, message) do
    if Map.has_key?(state.members, actor),
      do: {:error, Error.new(:permission_denied, message)},
      else: {:error, hidden()}
  end

  defp hidden, do: Error.new(:not_found, "гильдия не найдена")

  # Нельзя выдать права, которых нет у самого себя.
  defp within_own(state, actor, mask) do
    own = Permissions.in_guild(state, actor)

    if (Permissions.known(mask) &&& bnot(own)) == 0,
      do: :ok,
      else: {:error, Error.new(:permission_denied, "нельзя выдать права, которых нет у вас")}
  end

  defp outranks(state, actor, target) do
    cond do
      Permissions.owner?(state, target) ->
        {:error, Error.new(:permission_denied, "владельца нельзя")}

      actor == target ->
        {:error, Error.new(:permission_denied, "нельзя применить к себе")}

      Permissions.outranks?(state, actor, target) ->
        :ok

      true ->
        {:error, Error.new(:permission_denied, "участник выше вас по ролям")}
    end
  end

  defp manageable_role(state, actor, role) do
    if Permissions.above_role?(state, actor, role.position),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "роль выше вашей высшей роли")}
  end

  defp not_everyone(state, role) do
    if role.id == state.guild.id,
      do: {:error, Error.new(:invalid_argument, "@everyone нельзя удалить")},
      else: :ok
  end

  @limit_texts %{
    channel_limit: "каналов в гильдии",
    role_limit: "ролей в гильдии",
    guild_limit: "гильдий у пользователя"
  }

  defp below_limit(count, max, reason) do
    if count < max,
      do: :ok,
      else:
        {:error,
         Error.new(:limit_exceeded, "предел #{@limit_texts[reason]}: #{max}",
           reason: reason,
           params: %{max: max}
         )}
  end

  defp guild_count_ok(user_id) do
    count = Repo.aggregate(Member.of_user(user_id), :count)
    below_limit(count, @max_guilds_per_user, :guild_limit)
  end

  def check_name(name, field, max) do
    name = String.trim(name || "")

    if String.length(name) in 1..max,
      do: {:ok, name},
      else:
        {:error,
         Error.invalid(field, "название: от 1 до #{max} символов",
           reason: if(name == "", do: :required, else: :too_long),
           params: %{max: max, unit: :chars}
         )}
  end

  defp check_kind(kind)
       when kind in [
              :text,
              :voice,
              :category,
              :releases,
              :news,
              :forum,
              :media,
              :link,
              :stage,
              :broadcast
            ],
       do: :ok

  defp check_kind(_kind), do: {:error, Error.invalid("kind", "неизвестный вид канала")}

  defp check_parent(_state, _kind, nil), do: :ok

  defp check_parent(_state, :category, _parent_id),
    do: {:error, Error.invalid("parent_id", "категория не может лежать в категории")}

  defp check_parent(state, _kind, parent_id) do
    case Map.get(state.channels, parent_id) do
      %Channel{kind: :category} -> :ok
      _ -> {:error, Error.invalid("parent_id", "родитель — не категория этой гильдии")}
    end
  end

  # Цели существуют и не повторяются; права «не больше своих» — у меняющихся.
  defp check_bot_overwrites(state, actor, current, overwrites, cid) do
    by_role = fn rows ->
      for %{target: :role} = row <- rows, into: %{}, do: {row.target_id, {row.allow, row.deny}}
    end

    old = by_role.(current)
    new = by_role.(overwrites)

    first_error(Enum.uniq(Map.keys(old) ++ Map.keys(new)), fn id ->
      role = state.roles[id]

      if role && role.bot_id && old[id] != new[id] do
        {oa, od} = Map.get(old, id, {0, 0})
        {na, nd} = Map.get(new, id, {0, 0})

        with :ok <- require_guild(state, actor, :manage_guild),
             :ok <- manageable_role(state, actor, role),
             :ok <- within_own(state, actor, oa ||| od ||| na ||| nd) do
          if cid &&
               (Permissions.known(na ||| od) &&& bnot(Permissions.in_channel(state, actor, cid))) !=
                 0,
             do:
               {:error,
                Error.new(:permission_denied, "нельзя открыть боту недоступные вам права канала")},
             else: :ok
        end
      else
        :ok
      end
    end)
  end

  defp check_overwrites(state, actor, current, overwrites, cid) do
    targets = Enum.map(overwrites, &{&1.target, &1.target_id})
    old = Map.new(current, &{{&1.target, &1.target_id}, {&1.allow, &1.deny}})

    new =
      Map.new(
        overwrites,
        &{{&1.target, &1.target_id}, {Permissions.known(&1.allow), Permissions.known(&1.deny)}}
      )

    changed_masks =
      for key <- Enum.uniq(Map.keys(old) ++ Map.keys(new)),
          Map.get(old, key) != Map.get(new, key) do
        {old_allow, old_deny} = Map.get(old, key, {0, 0})
        {new_allow, new_deny} = Map.get(new, key, {0, 0})
        old_allow ||| old_deny ||| new_allow ||| new_deny
      end

    with :ok <-
           if(Enum.uniq(targets) == targets,
             do: :ok,
             else: {:error, Error.invalid("overwrites", "цель дважды")}
           ),
         :ok <- check_bot_overwrites(state, actor, current, overwrites, cid),
         :ok <- first_error(overwrites, &check_overwrite_target(state, &1)) do
      first_error(changed_masks, &within_own(state, actor, &1))
    end
  end

  defp first_error(items, check) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case check.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp overwrite_row(channel_id, overwrite) do
    %Overwrite{
      channel_id: channel_id,
      target: overwrite.target,
      target_id: overwrite.target_id,
      allow: Permissions.known(overwrite.allow),
      deny: Permissions.known(overwrite.deny)
    }
  end

  defp check_overwrite_target(state, %{target: :role, target_id: id}) do
    if Map.has_key?(state.roles, id),
      do: :ok,
      else: {:error, Error.invalid("overwrite.target_id", "нет такой роли")}
  end

  defp check_overwrite_target(state, %{target: :member, target_id: id}) do
    if Map.has_key?(state.members, id),
      do: :ok,
      else: {:error, Error.invalid("overwrite.target_id", "нет такого участника")}
  end

  defp check_overwrite_target(_state, _overwrite),
    do: {:error, Error.invalid("overwrite.target", "цель — роль или участник")}

  defp fetch_channel(state, channel_id) do
    case Map.fetch(state.channels, channel_id) do
      {:ok, channel} -> {:ok, channel}
      :error -> {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  defp fetch_role(state, role_id) do
    case Map.fetch(state.roles, role_id) do
      {:ok, role} -> {:ok, role}
      :error -> {:error, Error.new(:not_found, "роль не найдена")}
    end
  end

  defp fetch_member(state, user_id) do
    case Map.fetch(state.members, user_id) do
      {:ok, member} -> {:ok, member}
      :error -> {:error, Error.new(:not_found, "участник не найден")}
    end
  end

  # Пауза инвайтов (Р44). Превью инвайта работает: по `guild.invites_paused`
  # клиент покажет причину.
  defp invites_open(%State{guild: %{invites_paused: true}}),
    do: {:error, Error.new(:permission_denied, "приглашения гильдии приостановлены")}

  defp invites_open(_state), do: :ok

  defp usable_invite(state, code) do
    case Repo.one(Invite.by_code(code)) do
      %Invite{guild_id: guild_id} = invite when guild_id == state.guild.id ->
        if usable?(invite, DateTime.utc_now()),
          do: {:ok, invite},
          else: {:error, invalid_invite()}

      _ ->
        {:error, invalid_invite()}
    end
  end

  defp usable?(invite, now), do: Invite.usable?(invite, now)

  defp invalid_invite, do: Error.new(:not_found, "инвайт недействителен или исчерпан")

  # --- Изменения ---

  defp guild_changes(state, attrs) do
    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      # Системный и AFK-канал (паритет 2.3, Р364): 0 — убрать.
      {:system_channel_id, channel_id}, {:ok, changes} ->
        case channel_ref(state, channel_id, [:text, :news], "system_channel_id") do
          {:ok, id} -> {:cont, {:ok, [system_channel_id: id] ++ changes}}
          error -> {:halt, error}
        end

      {:afk_channel_id, channel_id}, {:ok, changes} ->
        case channel_ref(state, channel_id, [:voice], "afk_channel_id") do
          {:ok, id} -> {:cont, {:ok, [afk_channel_id: id] ++ changes}}
          error -> {:halt, error}
        end

      {:afk_timeout_s, seconds}, {:ok, changes} when seconds in 60..3600 ->
        {:cont, {:ok, [afk_timeout_s: seconds] ++ changes}}

      {:afk_timeout_s, _seconds}, _acc ->
        {:halt,
         {:error, Error.invalid("afk_timeout_s", "время до переноса: от 60 до 3600 секунд")}}

      {:suppress_join_notices, suppress}, {:ok, changes} ->
        {:cont, {:ok, [suppress_join_notices: suppress] ++ changes}}

      {:hide_owner_crown, hide}, {:ok, changes} ->
        {:cont, {:ok, [hide_owner_crown: hide] ++ changes}}

      {:flexible_channel_names, flexible}, {:ok, changes} ->
        {:cont, {:ok, [flexible_channel_names: flexible] ++ changes}}

      # 18+ и предупреждение у всего сообщества (Р364).
      {:nsfw, nsfw}, {:ok, changes} ->
        {:cont, {:ok, [nsfw: nsfw] ++ changes}}

      {:content_warning, warning}, {:ok, changes} ->
        {:cont, {:ok, [content_warning: warning] ++ changes}}

      {key, value}, {:ok, changes}
      when key in [:allow_emoji_cloning, :allow_sticker_cloning, :visits_enabled] ->
        {:cont, {:ok, [{key, value}] ++ changes}}

      {:explicit_content_filter, level}, {:ok, changes} when level in 0..2 ->
        {:cont, {:ok, [explicit_content_filter: level] ++ changes}}

      {:explicit_content_filter, _}, _ ->
        {:halt, {:error, Error.invalid("explicit_content_filter", "неизвестный режим")}}

      {:message_history_cutoff_ms, ms}, {:ok, changes} when is_integer(ms) and ms >= 0 ->
        if ms <= System.system_time(:millisecond) do
          {:cont, {:ok, [message_history_cutoff_ms: ms] ++ changes}}
        else
          {:halt,
           {:error, Error.invalid("message_history_cutoff_ms", "выберите дату не в будущем")}}
        end

      {:message_history_cutoff_ms, _}, _ ->
        {:halt, {:error, Error.invalid("message_history_cutoff_ms", "неверная дата")}}

      {:member_dms_disabled, disabled}, {:ok, changes} ->
        {:cont, {:ok, [member_dms_disabled: disabled] ++ changes}}

      {:content_warning_text, text}, {:ok, changes} ->
        case Mature.warning_text(text) do
          {:ok, text} -> {:cont, {:ok, [content_warning_text: text] ++ changes}}
          error -> {:halt, error}
        end

      {:verification_level, level}, {:ok, changes} ->
        if level in Verification.levels(),
          do: {:cont, {:ok, [verification_level: level] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("verification_level", "неизвестный уровень проверки")}}

      {:name, name}, {:ok, changes} ->
        case check_name(name, "name", 100) do
          {:ok, name} -> {:cont, {:ok, [name: name] ++ changes}}
          error -> {:halt, error}
        end

      {:description, description}, {:ok, changes} ->
        {:cont, {:ok, [description: String.slice(description, 0, 1024)] ++ changes}}

      # Картинки и их размеры пишет `Images.changes/1` (Р282, Р289).
      {key, _value}, acc when key in @image_keys ->
        {:cont, acc}

      {:detached_banner, detached}, {:ok, changes} ->
        {:cont, {:ok, [detached_banner: detached] ++ changes}}

      {:splash_card_alignment, alignment}, {:ok, changes}
      when alignment in [:center, :left, :right] ->
        {:cont, {:ok, [splash_card_alignment: alignment] ++ changes}}

      {:default_notification_level, level}, {:ok, changes}
      when level in [:inherit, :all, :mentions, :none] ->
        {:cont, {:ok, [default_notification_level: level] ++ changes}}

      {:invites_paused, paused}, {:ok, changes} ->
        {:cont, {:ok, [invites_paused: paused] ++ changes}}

      {:join_from_home, allowed}, {:ok, changes} ->
        {:cont, {:ok, [join_from_home: allowed] ++ changes}}

      {:default_notification_level, _unknown}, _acc ->
        {:halt,
         {:error, Error.invalid("default_notification_level", "неизвестный уровень уведомлений")}}
    end)
  end

  # Канал сообщества нужного вида для его настроек; 0 — нет канала.
  defp channel_ref(_state, 0, _kinds, _field), do: {:ok, nil}

  defp channel_ref(state, channel_id, kinds, field) do
    if Map.get(state.channels, channel_id, %{kind: nil}).kind in kinds,
      do: {:ok, channel_id},
      else:
        {:error,
         Error.invalid(
           field,
           "нужен #{Enum.map_join(kinds, " или ", &channel_kind_name/1)} канал этого сообщества"
         )}
  end

  defp channel_kind_name(:text), do: "текстовый"
  defp channel_kind_name(:news), do: "новостной"
  defp channel_kind_name(:broadcast), do: "стрим"
  defp channel_kind_name(:stage), do: "трибуна"
  defp channel_kind_name(:voice), do: "голосовой"

  defp channel_changes(state, actor, channel, attrs) do
    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      # Вид меняется только текстовый ↔ новостной — правила имени у обоих одни (Р364).
      {:name, name}, {:ok, changes} ->
        case check_name(name, "name", 100) do
          {:ok, name} ->
            {:cont, {:ok, [name: ChannelNames.fit(state.guild, channel.kind, name)] ++ changes}}

          error ->
            {:halt, error}
        end

      {:url, value}, {:ok, changes} ->
        case Channel.link_url(channel.kind, value) do
          {:ok, nil} -> {:cont, {:ok, changes}}
          {:ok, url} -> {:cont, {:ok, [url: url] ++ changes}}
          error -> {:halt, error}
        end

      {:forum, patch}, {:ok, changes} ->
        case Forum.apply_settings(channel.kind, channel.forum, patch, state.emojis) do
          {:ok, forum} -> {:cont, {:ok, [forum: forum] ++ changes}}
          error -> {:halt, error}
        end

      {:topic, topic}, {:ok, changes} ->
        if Forum.forum?(channel.kind) and String.length(topic) > 4096 do
          {:halt, {:error, Error.invalid("topic", "правила форума до 4096 символов")}}
        else
          {:cont,
           {:ok, [topic: String.slice(topic, 0, Forum.topic_limit(channel.kind))] ++ changes}}
        end

      {:position, position}, {:ok, changes} ->
        {:cont, {:ok, [position: position] ++ changes}}

      {:parent_id, 0}, {:ok, changes} ->
        {:cont, {:ok, [parent_id: nil] ++ changes}}

      {:parent_id, parent_id}, {:ok, changes} ->
        case check_parent(state, channel.kind, parent_id) do
          :ok -> {:cont, {:ok, [parent_id: parent_id] ++ changes}}
          error -> {:halt, error}
        end

      {:nsfw, nsfw}, {:ok, changes} ->
        if channel.kind == :link or Forum.supports_chat_settings?(channel.kind),
          do: {:cont, {:ok, [nsfw: nsfw] ++ changes}},
          else: {:halt, {:error, Error.invalid("nsfw", "недоступно для этого вида канала")}}

      # Своё предупреждение (Р364) — там же, где отметка 18+.
      {key, value}, {:ok, changes} when key in [:content_warning, :content_warning_text] ->
        cond do
          channel.kind != :link and not Forum.supports_chat_settings?(channel.kind) ->
            {:halt, {:error, Error.invalid(to_string(key), "недоступно для этого вида канала")}}

          key == :content_warning ->
            {:cont, {:ok, [content_warning: value] ++ changes}}

          true ->
            case Mature.warning_text(value) do
              {:ok, text} -> {:cont, {:ok, [content_warning_text: text] ++ changes}}
              error -> {:halt, error}
            end
        end

      # Медленный режим — у текстового и чата голосового (Р353); ноль («выключен») клиент шлёт и с другими
      # каналами.
      {:slowmode_ms, 0}, {:ok, changes}
      when channel.kind not in [:text, :news, :voice, :stage, :broadcast, :forum, :media] ->
        {:cont, {:ok, changes}}

      {:slowmode_ms, ms}, {:ok, changes} ->
        cond do
          not Forum.supports_chat_settings?(channel.kind) ->
            {:halt, {:error, Error.invalid("slowmode_ms", "недоступно для этого вида канала")}}

          ms > @max_slowmode_ms ->
            {:halt, {:error, Error.invalid("slowmode_ms", "не больше 6 часов")}}

          true ->
            {:cont, {:ok, [slowmode_ms: ms] ++ changes}}
        end

      {key, value}, {:ok, changes} when key in [:user_limit, :bitrate] ->
        limits = %{user_limit: 0, bitrate: 0} |> Map.put(key, value)

        cond do
          channel.kind not in [:voice, :stage, :broadcast] ->
            {:halt,
             {:error,
              Error.invalid(to_string(key), "предел и битрейт — только у голосового канала")}}

          error = voice_limits_error(channel.kind, limits.user_limit, limits.bitrate) ->
            {:halt, {:error, error}}

          true ->
            {:cont, {:ok, [{key, value}] ++ changes}}
        end

      # Шифрование звонка (Ш7д, Р326): смена заканчивает идущий звонок — подключения помнят
      # прежний флаг (`Kitsulan.Voice.Connections.recheck/2`).
      {:e2ee, false}, {:ok, changes} when channel.kind != :voice ->
        {:cont, {:ok, changes}}

      {:e2ee, e2ee}, {:ok, changes} ->
        if channel.kind == :voice,
          do: {:cont, {:ok, [e2ee: e2ee] ++ changes}},
          else:
            {:halt,
             {:error, Error.invalid("e2ee", "шифрование звонка — только у голосового канала")}}

      # Узел звонков (Р341): идущий звонок доживает на прежнем узле. Ноль («Автоматически») клиент
      # шлёт и с другими каналами.
      {:voice_node, 0}, {:ok, changes} when channel.kind not in [:voice, :stage, :broadcast] ->
        {:cont, {:ok, changes}}

      {:voice_node, node_id}, {:ok, changes} ->
        if channel.kind in [:voice, :stage, :broadcast],
          do: {:cont, {:ok, [voice_node_id: node_id] ++ changes}},
          else:
            {:halt,
             {:error, Error.invalid("voice_node", "узел звонков — только у голосового канала")}}

      # Подключений одного человека (Р369): подключения сверх нового предела доживают.
      {:voice_connection_limit, limit}, {:ok, changes} ->
        if channel.kind == :voice and connection_limit?(limit),
          do: {:cont, {:ok, [voice_connection_limit: limit] ++ changes}},
          else: {:halt, {:error, connection_limit_error()}}

      {:public_archive, mode}, {:ok, changes} ->
        case public_archive(state, actor, channel, mode) do
          {:ok, archive} -> {:cont, {:ok, archive ++ changes}}
          error -> {:halt, error}
        end

      # Умолчания веток (Р360) — у текстового и новостного; ноль клиент шлёт и с другими.
      {key, 0}, {:ok, changes}
      when key in [:default_auto_archive_minutes, :default_thread_slowmode_ms] and
             channel.kind not in [:text, :news, :forum, :media] ->
        {:cont, {:ok, changes}}

      {key, value}, {:ok, changes}
      when key in [:default_auto_archive_minutes, :default_thread_slowmode_ms] ->
        {minutes, ms} =
          if key == :default_auto_archive_minutes, do: {value, 0}, else: {0, value}

        cond do
          channel.kind not in [:text, :news, :forum, :media] ->
            {:halt,
             {:error,
              Error.invalid(
                to_string(key),
                "этот канал не поддерживает ветки"
              )}}

          error = Channel.thread_defaults_error(minutes, ms) ->
            {:halt, {:error, error}}

          true ->
            {:cont, {:ok, [{key, value}] ++ changes}}
        end

      {:kind, kind}, {:ok, changes} ->
        case news_kind(channel, kind) do
          :same -> {:cont, {:ok, changes}}
          :ok -> {:cont, {:ok, [kind: kind] ++ changes}}
          error -> {:halt, error}
        end
    end)
  end

  # Вид меняется только текстовый ↔ новостной (Р359); подписанный на чужие новости канал новостным не
  # становится — как у Fluxer.
  defp news_kind(%Channel{kind: kind}, kind), do: :same

  defp news_kind(%Channel{kind: :text} = channel, :news) do
    cond do
      Kitsulan.News.follows_others?(channel.id) ->
        {:error,
         Error.new(
           :failed_precondition,
           "канал подписан на новостные каналы — сначала отпишите его",
           reason: :channel_follows_others
         )}

      # В новостном приватных веток нет (Р360), как у Fluxer.
      Kitsulan.Threads.private_in?(channel.id) ->
        {:error,
         Error.new(:failed_precondition, "в канале есть приватные ветки",
           reason: :channel_has_threads
         )}

      true ->
        :ok
    end
  end

  defp news_kind(%Channel{kind: :news}, :text), do: :ok

  defp news_kind(_channel, _kind),
    do: {:error, Error.invalid("kind", "вид меняется только у текстового и новостного канала")}

  # Публичный архив выносит переписку за пределы гильдии — право гильдии
  # целиком, а не каналов (Р47). Каждое включение задаёт границу заново.
  defp public_archive(state, actor, channel, mode) do
    cond do
      mode not in [:off, :whole_history, :from_now] ->
        {:error, Error.invalid("public_archive", "неизвестный режим архива")}

      not Permissions.has?(Permissions.in_guild(state, actor), :manage_guild) ->
        {:error, Error.new(:permission_denied, "публичный архив включает право manage_guild")}

      channel.kind not in [:text, :news] ->
        {:error, Error.invalid("public_archive", "только у текстового канала")}

      mode == :off ->
        {:ok, [public_archive: false, public_since: nil]}

      mode == :whole_history ->
        {:ok, [public_archive: true, public_since: nil]}

      mode == :from_now ->
        {:ok, [public_archive: true, public_since: DateTime.utc_now()]}
    end
  end

  defp role_changes(state, actor, role, attrs) do
    everyone? = role.id == state.guild.id

    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      {key, _}, _acc
      when everyone? and key in [:name, :position, :hoist, :hoist_position, :mentionable] ->
        {:halt,
         {:error, Error.invalid(Atom.to_string(key), "у @everyone меняются только права и цвет")}}

      {:name, name}, {:ok, changes} ->
        case check_name(name, "name", 100) do
          {:ok, name} -> {:cont, {:ok, [name: name] ++ changes}}
          error -> {:halt, error}
        end

      {:permissions, mask}, {:ok, changes} ->
        case within_own(state, actor, mask) do
          :ok -> {:cont, {:ok, [permissions: Permissions.known(mask)] ++ changes}}
          error -> {:halt, error}
        end

      {:hoist_position, position}, {:ok, changes} ->
        if position in 0..@max_roles do
          value = if position == 0, do: nil, else: position
          {:cont, {:ok, [hoist_position: value] ++ changes}}
        else
          {:halt, {:error, Error.invalid("hoist_position", "позиция вне диапазона")}}
        end

      {:position, position}, {:ok, changes} ->
        if position >= 1 and Permissions.above_role?(state, actor, position) and
             position < map_size(state.roles),
           do: {:cont, {:ok, [position: position] ++ changes}},
           else: {:halt, {:error, Error.invalid("position", "позиция вне ваших ролей")}}

      {key, value}, {:ok, changes} when key in [:color, :hoist, :mentionable] ->
        {:cont, {:ok, [{key, value}] ++ changes}}

      # Значок (Р292): картинка или Unicode-эмодзи — заданное одно убирает другое; пусто — убрать.
      {:icon_blake3, ""}, {:ok, changes} ->
        {:cont, {:ok, [icon_blake3: nil] ++ changes}}

      {:icon_blake3, hash}, {:ok, changes} ->
        {:cont, {:ok, [icon_blake3: hash, unicode_emoji: ""] ++ changes}}

      {:unicode_emoji, ""}, {:ok, changes} ->
        {:cont, {:ok, [unicode_emoji: ""] ++ changes}}

      {:unicode_emoji, emoji}, {:ok, changes} ->
        case Kitsulan.Messages.Emoji.check(emoji) do
          {:ok, emoji} -> {:cont, {:ok, [unicode_emoji: emoji, icon_blake3: nil] ++ changes}}
          {:error, _} -> {:halt, {:error, Error.invalid("unicode_emoji", "один Unicode-эмодзи")}}
        end
    end)
  end

  # Значок роли (Р292): прежний — если сменился или убран; поставленный заново тот же — лишняя ссылка.
  defp released_icons(role, updated, attrs) do
    old = role.icon_blake3
    placed = Map.get(attrs, :icon_blake3)
    placed = if is_binary(placed) and placed != "", do: placed

    if(old != nil and old != updated.icon_blake3, do: [old], else: []) ++
      if placed != nil and placed == old, do: [placed], else: []
  end

  defp nickname_change(_state, _actor, member, nil), do: {:ok, member.nickname}

  defp nickname_change(state, actor, member, nickname) do
    nickname = nickname |> String.trim() |> String.slice(0, 32)
    own? = actor == member.user_id
    permission = if own?, do: :change_nickname, else: :manage_nicknames
    mask = Permissions.in_guild(state, actor)

    cond do
      not Permissions.has?(mask, permission) ->
        {:error, Error.new(:permission_denied, "нет права #{permission}")}

      own? ->
        {:ok, nickname}

      true ->
        with :ok <- outranks(state, actor, member.user_id), do: {:ok, nickname}
    end
  end

  defp roles_change(_state, _actor, member, %{replace_roles: false}), do: {:ok, member.role_ids}

  defp roles_change(state, actor, member, %{role_ids: role_ids}) do
    role_ids = Enum.uniq(role_ids)
    changed = (role_ids -- member.role_ids) ++ (member.role_ids -- role_ids)

    cond do
      not Permissions.has?(Permissions.in_guild(state, actor), :manage_roles) ->
        {:error, Error.new(:permission_denied, "нет права manage_roles")}

      Enum.any?(role_ids, &(not Map.has_key?(state.roles, &1) or &1 == state.guild.id)) ->
        {:error, Error.invalid("role_ids", "нет такой роли")}

      Enum.any?(role_ids, &(state.roles[&1].bot_id != nil)) ->
        {:error, Error.invalid("role_ids", "Роль бота нельзя назначить участнику")}

      Enum.any?(changed, &(not Permissions.above_role?(state, actor, state.roles[&1].position))) ->
        {:error, Error.new(:permission_denied, "роль выше вашей высшей роли")}

      actor != member.user_id and not Permissions.outranks?(state, actor, member.user_id) ->
        {:error, Error.new(:permission_denied, "участник выше вас по ролям")}

      true ->
        {:ok, role_ids}
    end
  end

  # --- Внутреннее ---

  defp next_channel_position(state, parent_id) do
    state.channels
    |> Map.values()
    |> Enum.filter(&(&1.parent_id == parent_id))
    |> Enum.map(& &1.position)
    |> Enum.max(fn -> -1 end)
    |> Kernel.+(1)
  end

  defp move_role(state, role, position) do
    {from, to} = {role.position, position}
    id = state.guild.id

    {query, shift} =
      if to > from,
        do:
          {from(r in Role, where: r.guild_id == ^id and r.position > ^from and r.position <= ^to),
           -1},
        else:
          {from(r in Role, where: r.guild_id == ^id and r.position >= ^to and r.position < ^from),
           1}

    Repo.update_all(query, inc: [position: shift])
    Repo.update_all(from(r in Role, where: r.id == ^role.id), set: [position: to])

    roles =
      Map.new(state.roles, fn {rid, r} ->
        cond do
          rid == role.id ->
            {rid, %{r | position: to}}

          to > from and r.position > from and r.position <= to ->
            {rid, %{r | position: r.position - 1}}

          to < from and r.position >= to and r.position < from ->
            {rid, %{r | position: r.position + 1}}

          true ->
            {rid, r}
        end
      end)

    %{state | roles: roles}
  end

  defp replace_channel_overwrites(state, channel, overwrites) do
    updated = %{channel | overwrites: overwrites}

    {:ok, updated, put_in(state.channels[channel.id], updated),
     [{:channel_updated, updated}, :permissions_changed]}
  end

  defp same_target?(ow, target, target_id), do: ow.target == target and ow.target_id == target_id

  defp spend_invite!(invite) do
    {1, _} = Repo.update_all(from(i in Invite, where: i.code == ^invite.code), inc: [uses: 1])

    if invite.allow_visit and invite.max_uses > 0 and invite.uses + 1 >= invite.max_uses do
      Repo.delete_all(from v in Kitsulan.Guilds.Visit, where: v.code == ^invite.code)
    end

    :spent
  end

  # Своё участие — строка потока аккаунта вступившего (Р87); вызывать в
  # транзакции вступления. Отсчёт непрочитанного — от рубежа генератора узла
  # (Р313), а не от часов: id сообщений могут их опережать.
  defp insert_member!(guild_id, user_id, source) do
    origin =
      case source do
        kind when kind in [:home, :directory] ->
          %Member{join_source: kind}

        %Invite{} = invite ->
          %Member{
            join_source: if(invite.vanity, do: :vanity, else: :invite),
            source_invite_code: invite.code,
            inviter_id: invite.inviter_id,
            temporary: invite.temporary
          }
      end

    member =
      Repo.insert!(%{
        origin
        | guild_id: guild_id,
          user_id: user_id,
          joined_at: DateTime.utc_now(),
          joined_id: Kitsulan.Snowflake.fence(),
          version: Kitsulan.Settings.join_version!(user_id, guild_id)
      })

    # Тайм-аут держится и после выхода (паритет 2.2): вернувшийся снова под ним.
    %{
      member
      | role_ids: [],
        timeout_until_ms: Kitsulan.Guilds.Timeouts.of(guild_id, user_id),
        second_factor: TwoFactor.has?(user_id)
    }
  end

  defp member_query(member) do
    from m in Member, where: m.guild_id == ^member.guild_id and m.user_id == ^member.user_id
  end

  # Строки настроек уведомлений уходят из базы вместе с участием (каскад).
  defp remove_member(state, user_id) do
    %{
      state
      | members: Map.delete(state.members, user_id),
        mention_filters: Map.delete(state.mention_filters, user_id)
    }
  end
end
