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

  alias Kitsulan.{Error, Repo, Secret, Snowflake}
  alias Kitsulan.Guilds.{Ban, Channel, Invite, Member, Overwrite, Permissions, Role, State}
  alias Kitsulan.Identity.User

  @max_channels 500
  @max_roles 250
  @max_guilds_per_user 100

  # --- Гильдия ---

  def update_guild(%State{} = state, actor, attrs) do
    with :ok <- require_guild(state, actor, :manage_guild),
         {:ok, changes} <- guild_changes(attrs) do
      guild = state.guild |> Ecto.Changeset.change(changes) |> Repo.update!()
      {:ok, guild, %{state | guild: guild}, [{:guild_updated, guild}]}
    end
  end

  def delete_guild(%State{} = state, actor) do
    if Permissions.owner?(state, actor) do
      Repo.delete!(state.guild)
      {:stop, :deleted, [{:guild_deleted, state.guild.id}]}
    else
      deny_or_hide(state, actor, "удалить гильдию может только владелец")
    end
  end

  # --- Каналы ---

  def create_channel(%State{} = state, actor, attrs) do
    with :ok <- require_guild(state, actor, :manage_channels),
         :ok <- below_limit(map_size(state.channels), @max_channels, "каналов в гильдии"),
         {:ok, name} <- check_name(attrs.name, "name", 100),
         :ok <- check_kind(attrs.kind),
         :ok <- check_parent(state, attrs.kind, attrs.parent_id) do
      position = attrs[:position] || next_channel_position(state, attrs.parent_id)

      channel =
        Repo.insert!(%Channel{
          id: Snowflake.next_id(),
          guild_id: state.guild.id,
          parent_id: attrs.parent_id,
          kind: attrs.kind,
          name: name,
          position: position
        })

      state = put_in(state.channels[channel.id], channel)
      {:ok, channel, state, [{:channel_created, channel}]}
    end
  end

  def update_channel(%State{} = state, actor, channel_id, attrs) do
    with :ok <- require_guild(state, actor, :manage_channels),
         {:ok, channel} <- fetch_channel(state, channel_id),
         {:ok, changes} <- channel_changes(state, actor, channel, attrs) do
      updated = channel |> Ecto.Changeset.change(changes) |> Repo.update!()
      updated = %{updated | overwrites: channel.overwrites}
      state = put_in(state.channels[channel.id], updated)
      # Новый родитель — новые унаследованные права (Р34).
      extra = if Keyword.has_key?(changes, :parent_id), do: [:permissions_changed], else: []
      {:ok, updated, state, [{:channel_updated, updated} | extra]}
    end
  end

  def delete_channel(%State{} = state, actor, channel_id) do
    with :ok <- require_guild(state, actor, :manage_channels),
         {:ok, channel} <- fetch_channel(state, channel_id) do
      Repo.delete!(channel)

      # База отвязала дочерние каналы сама (on_delete: :nilify_all).
      channels =
        state.channels
        |> Map.delete(channel.id)
        |> Map.new(fn {id, c} ->
          {id, if(c.parent_id == channel.id, do: %{c | parent_id: nil}, else: c)}
        end)

      {:ok, :deleted, %{state | channels: channels}, [{:channel_deleted, channel.id}]}
    end
  end

  def set_overwrite(%State{} = state, actor, channel_id, overwrite) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, channel} <- fetch_channel(state, channel_id),
         :ok <- check_overwrite_target(state, overwrite),
         :ok <- within_own(state, actor, overwrite.allow ||| overwrite.deny) do
      row = %Overwrite{
        channel_id: channel.id,
        target: overwrite.target,
        target_id: overwrite.target_id,
        allow: Permissions.known(overwrite.allow),
        deny: Permissions.known(overwrite.deny)
      }

      Repo.insert!(row,
        on_conflict: [set: [allow: row.allow, deny: row.deny]],
        conflict_target: [:channel_id, :target, :target_id]
      )

      overwrites =
        [row | Enum.reject(channel.overwrites, &same_target?(&1, row.target, row.target_id))]

      replace_channel_overwrites(state, channel, overwrites)
    end
  end

  def delete_overwrite(%State{} = state, actor, channel_id, target, target_id) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, channel} <- fetch_channel(state, channel_id) do
      Repo.delete_all(
        from o in Overwrite,
          where: o.channel_id == ^channel.id and o.target == ^target and o.target_id == ^target_id
      )

      overwrites = Enum.reject(channel.overwrites, &same_target?(&1, target, target_id))
      replace_channel_overwrites(state, channel, overwrites)
    end
  end

  # --- Роли ---

  def create_role(%State{} = state, actor, attrs) do
    with :ok <- require_guild(state, actor, :manage_roles),
         :ok <- below_limit(map_size(state.roles), @max_roles, "ролей в гильдии"),
         {:ok, name} <- check_name(attrs.name, "name", 100),
         :ok <- within_own(state, actor, attrs.permissions) do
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
          color: attrs.color,
          position: 1,
          permissions: Permissions.known(attrs.permissions)
        })

      roles =
        state.roles
        |> Map.new(fn {id, r} ->
          {id, if(r.position >= 1, do: %{r | position: r.position + 1}, else: r)}
        end)
        |> Map.put(role.id, role)

      {:ok, role, %{state | roles: roles}, [{:role_created, role}]}
    end
  end

  def update_role(%State{} = state, actor, role_id, attrs) do
    with :ok <- require_guild(state, actor, :manage_roles),
         {:ok, role} <- fetch_role(state, role_id),
         :ok <- manageable_role(state, actor, role),
         {:ok, changes} <- role_changes(state, actor, role, attrs) do
      {position, changes} = Keyword.pop(changes, :position)
      state = if position, do: move_role(state, role, position), else: state
      role = Map.fetch!(state.roles, role.id)
      updated = role |> Ecto.Changeset.change(changes) |> Repo.update!()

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
      Repo.delete!(role)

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

      {:ok, :deleted, %{state | roles: roles, members: members},
       [{:role_deleted, role.id}, :permissions_changed]}
    end
  end

  # --- Участники ---

  def update_member(%State{} = state, actor, user_id, attrs) do
    with :ok <- require_member(state, actor),
         {:ok, member} <- fetch_member(state, user_id),
         {:ok, nickname} <- nickname_change(state, actor, member, attrs.nickname),
         {:ok, role_ids} <- roles_change(state, actor, member, attrs) do
      Repo.transaction(fn ->
        if nickname != member.nickname do
          Repo.update_all(member_query(member), set: [nickname: nickname])
        end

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
      end)

      updated = %{member | nickname: nickname, role_ids: role_ids}
      extra = if role_ids != member.role_ids, do: [:permissions_changed], else: []

      {:ok, updated, put_in(state.members[user_id], updated),
       [{:member_updated, updated} | extra]}
    end
  end

  def kick_member(%State{} = state, actor, user_id) do
    with :ok <- require_guild(state, actor, :kick_members),
         {:ok, member} <- fetch_member(state, user_id),
         :ok <- outranks(state, actor, member.user_id) do
      Repo.delete_all(member_query(member))
      {:ok, :kicked, remove_member(state, user_id), [{:member_removed, user_id}]}
    end
  end

  def ban_member(%State{} = state, actor, user_id, reason) do
    with :ok <- require_guild(state, actor, :ban_members),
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
      Repo.transaction(fn ->
        Repo.insert!(
          %Ban{
            guild_id: state.guild.id,
            user_id: user_id,
            reason: String.slice(reason, 0, 512),
            banned_by_id: actor
          },
          on_conflict: [set: [reason: String.slice(reason, 0, 512), banned_by_id: actor]],
          conflict_target: [:guild_id, :user_id]
        )

        Repo.delete_all(
          from m in Member, where: m.guild_id == ^state.guild.id and m.user_id == ^user_id
        )
      end)

      removed =
        if Map.has_key?(state.members, user_id), do: [{:member_removed, user_id}], else: []

      state = %{remove_member(state, user_id) | bans: MapSet.put(state.bans, user_id)}
      {:ok, :banned, state, removed ++ [{:ban_added, user_id}]}
    end
  end

  def unban_member(%State{} = state, actor, user_id) do
    with :ok <- require_guild(state, actor, :ban_members) do
      Repo.delete_all(
        from b in Ban, where: b.guild_id == ^state.guild.id and b.user_id == ^user_id
      )

      {:ok, :unbanned, %{state | bans: MapSet.delete(state.bans, user_id)},
       [{:ban_removed, user_id}]}
    end
  end

  def list_bans(%State{} = state, actor) do
    with :ok <- require_guild(state, actor, :ban_members) do
      bans =
        Repo.all(
          from b in Ban, where: b.guild_id == ^state.guild.id, order_by: [desc: b.inserted_at]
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

  def create_invite(%State{} = state, actor, channel_id, expires_in_s, max_uses) do
    with :ok <- invite_permission(state, actor, channel_id) do
      invite =
        Repo.insert!(%Invite{
          code: Secret.code(),
          guild_id: state.guild.id,
          channel_id: if(channel_id > 0, do: channel_id),
          inviter_id: actor,
          expires_at:
            if(expires_in_s > 0, do: DateTime.add(DateTime.utc_now(), expires_in_s, :second)),
          max_uses: max_uses
        })

      {:ok, invite, state, []}
    end
  end

  @doc "Инвайт и вид гильдии до вступления: без проверки прав."
  def preview(%State{} = state, code) do
    with {:ok, invite} <- usable_invite(state, code) do
      preview = %{
        invite: invite,
        guild: state.guild,
        member_count: map_size(state.members),
        online_count: MapSet.size(state.online)
      }

      {:ok, preview, state, []}
    end
  end

  def join_by_invite(%State{} = state, user_id, code) do
    cond do
      Map.has_key?(state.members, user_id) ->
        {:ok, state.guild, state, []}

      MapSet.member?(state.bans, user_id) ->
        {:error, Error.new(:permission_denied, "вы забанены в этой гильдии")}

      true ->
        with {:ok, invite} <- usable_invite(state, code),
             :ok <- invites_open(state),
             :ok <- guild_count_ok(user_id) do
          member =
            Repo.transaction(fn ->
              spend_invite!(invite)
              insert_member!(state.guild.id, user_id)
            end)
            |> elem(1)

          {:ok, state.guild, put_in(state.members[user_id], member),
           [{:member_added, member, Repo.get!(User, user_id)}]}
        end
    end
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
        {:ok, insert_member!(state.guild.id, user.id)}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{member: member, user: user} = steps} ->
          {:ok, steps, put_in(state.members[member.user_id], member),
           [{:member_added, member, user}]}

        {:error, step, reason, _} ->
          {:error, Kitsulan.Identity.account_error(step, reason)}
      end
    end
  end

  @doc "Выход (офлайн-действие, Р23): вступил снова позже выхода — не применяется."
  def leave_guild(%State{} = state, user_id, issued_at_ms) do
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
            Repo.delete_all(member_query(member))
            {:ok, true, remove_member(state, user_id), [{:member_removed, user_id}]}
        end
    end
  end

  # --- Проверки ---

  defp require_member(state, actor) do
    if Map.has_key?(state.members, actor), do: :ok, else: {:error, hidden()}
  end

  defp require_guild(state, actor, permission) do
    with :ok <- require_member(state, actor) do
      if Permissions.has?(Permissions.in_guild(state, actor), permission),
        do: :ok,
        else: {:error, Error.new(:permission_denied, "нет права #{permission}")}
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

  defp below_limit(count, max, what) do
    if count < max, do: :ok, else: {:error, Error.new(:limit_exceeded, "предел #{what}: #{max}")}
  end

  defp guild_count_ok(user_id) do
    count = Repo.aggregate(from(m in Member, where: m.user_id == ^user_id), :count)
    below_limit(count, @max_guilds_per_user, "гильдий у пользователя")
  end

  def check_name(name, field, max) do
    name = String.trim(name || "")

    if String.length(name) in 1..max,
      do: {:ok, name},
      else: {:error, Error.invalid(field, "название: от 1 до #{max} символов")}
  end

  defp check_kind(kind) when kind in [:text, :voice, :category], do: :ok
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
    now = DateTime.utc_now()

    case Repo.get(Invite, Secret.canonical_code(code)) do
      %Invite{guild_id: guild_id} = invite when guild_id == state.guild.id ->
        cond do
          invite.expires_at && DateTime.compare(invite.expires_at, now) != :gt ->
            {:error, invalid_invite()}

          invite.max_uses > 0 and invite.uses >= invite.max_uses ->
            {:error, invalid_invite()}

          true ->
            {:ok, invite}
        end

      _ ->
        {:error, invalid_invite()}
    end
  end

  defp invalid_invite, do: Error.new(:not_found, "инвайт недействителен или исчерпан")

  # --- Изменения ---

  defp guild_changes(attrs) do
    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      {:name, name}, {:ok, changes} ->
        case check_name(name, "name", 100) do
          {:ok, name} -> {:cont, {:ok, [name: name] ++ changes}}
          error -> {:halt, error}
        end

      {:description, description}, {:ok, changes} ->
        {:cont, {:ok, [description: String.slice(description, 0, 1024)] ++ changes}}

      {:icon_blake3, ""}, {:ok, changes} ->
        {:cont, {:ok, [icon_blake3: nil] ++ changes}}

      {:icon_blake3, icon}, {:ok, changes} ->
        {:cont, {:ok, [icon_blake3: icon] ++ changes}}

      {:default_notification_level, level}, {:ok, changes}
      when level in [:inherit, :all, :mentions, :none] ->
        {:cont, {:ok, [default_notification_level: level] ++ changes}}

      {:invites_paused, paused}, {:ok, changes} ->
        {:cont, {:ok, [invites_paused: paused] ++ changes}}

      {:default_notification_level, _unknown}, _acc ->
        {:halt,
         {:error, Error.invalid("default_notification_level", "неизвестный уровень уведомлений")}}
    end)
  end

  # До 6 часов, как в Discord.
  @max_slowmode_ms 6 * 3_600_000

  defp channel_changes(state, actor, channel, attrs) do
    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      {:name, name}, {:ok, changes} ->
        case check_name(name, "name", 100) do
          {:ok, name} -> {:cont, {:ok, [name: name] ++ changes}}
          error -> {:halt, error}
        end

      {:topic, topic}, {:ok, changes} ->
        {:cont, {:ok, [topic: String.slice(topic, 0, 1024)] ++ changes}}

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
        if channel.kind in [:text, :voice],
          do: {:cont, {:ok, [nsfw: nsfw] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("nsfw", "только у текстового и голосового канала")}}

      {:slowmode_ms, ms}, {:ok, changes} ->
        cond do
          channel.kind != :text ->
            {:halt, {:error, Error.invalid("slowmode_ms", "только у текстового канала")}}

          ms > @max_slowmode_ms ->
            {:halt, {:error, Error.invalid("slowmode_ms", "не больше 6 часов")}}

          true ->
            {:cont, {:ok, [slowmode_ms: ms] ++ changes}}
        end

      {:public_archive, mode}, {:ok, changes} ->
        case public_archive(state, actor, channel, mode) do
          {:ok, archive} -> {:cont, {:ok, archive ++ changes}}
          error -> {:halt, error}
        end
    end)
  end

  # Публичный архив выносит переписку за пределы гильдии — право гильдии
  # целиком, а не каналов (Р47). Каждое включение задаёт границу заново.
  defp public_archive(state, actor, channel, mode) do
    cond do
      mode not in [:off, :whole_history, :from_now] ->
        {:error, Error.invalid("public_archive", "неизвестный режим архива")}

      not Permissions.has?(Permissions.in_guild(state, actor), :manage_guild) ->
        {:error, Error.new(:permission_denied, "публичный архив включает право manage_guild")}

      channel.kind != :text ->
        {:error, Error.invalid("public_archive", "только у текстового канала")}

      mode == :off ->
        {:ok, [public_archive: false, public_since_ms: 0]}

      mode == :whole_history ->
        {:ok, [public_archive: true, public_since_ms: 0]}

      mode == :from_now ->
        {:ok, [public_archive: true, public_since_ms: System.os_time(:millisecond)]}
    end
  end

  defp role_changes(state, actor, role, attrs) do
    everyone? = role.id == state.guild.id

    Enum.reduce_while(attrs, {:ok, []}, fn
      {_key, nil}, acc ->
        {:cont, acc}

      {key, _}, _acc when everyone? and key in [:name, :position, :hoist, :mentionable] ->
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

      {:position, position}, {:ok, changes} ->
        if position >= 1 and Permissions.above_role?(state, actor, position) and
             position < map_size(state.roles),
           do: {:cont, {:ok, [position: position] ++ changes}},
           else: {:halt, {:error, Error.invalid("position", "позиция вне ваших ролей")}}

      {key, value}, {:ok, changes} when key in [:color, :hoist, :mentionable] ->
        {:cont, {:ok, [{key, value}] ++ changes}}
    end)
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
    :spent
  end

  defp insert_member!(guild_id, user_id) do
    member =
      Repo.insert!(%Member{guild_id: guild_id, user_id: user_id, joined_at: DateTime.utc_now()})

    %{member | role_ids: []}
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
