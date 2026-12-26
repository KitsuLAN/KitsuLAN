defmodule Kitsulan.Guilds.Visit do
  @moduledoc """
  Визит по приглашению (Р379). Одна строка на аккаунт. Визит не входит
  в State.members и не даёт прав ни одной команде участника.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Kitsulan.{Error, Guilds, Repo}
  alias Kitsulan.Guilds.{Commands, Invite, Permissions, Server, State}

  @primary_key {:user_id, :id, autogenerate: false}
  schema "guild_visits" do
    field :guild_id, :id
    field :code, :string
    field :started_at, :utc_datetime_usec
  end

  @ttl 86400
  def ttl, do: @ttl

  def sweep do
    cutoff = DateTime.add(DateTime.utc_now(), -@ttl, :second)
    {count, _} = Repo.delete_all(from v in __MODULE__, where: v.started_at <= ^cutoff)
    count
  end

  def topic(id), do: "guild-visit:#{id}"

  defp changed(user),
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user}", :visit_changed)

  defp denied, do: {:error, Error.new(:permission_denied, "визит недоступен")}
  defp missing, do: {:error, Error.new(:not_found, "визит не найден")}

  def check_owner(state, user, attrs) do
    if not is_nil(attrs[:visits_enabled]) and not Permissions.owner?(state, user),
      do: denied(),
      else: :ok
  end

  def configure(id, user, code, allow) do
    with {:ok, _} = ok <- Server.run(id, {__MODULE__, :configure_command, [user, code, allow]}) do
      notify(id)
      ok
    end
  end

  def configure_command(state, user, code, allow) do
    with true <- Permissions.owner?(state, user),
         true <- not allow or state.guild.visits_enabled,
         %Invite{guild_id: id, vanity: false} = invite when id == state.guild.id <-
           Repo.one(Invite.by_code(code)) do
      Repo.transaction(fn ->
        Repo.update!(Ecto.Changeset.change(invite, allow_visit: allow))
        unless allow, do: Repo.delete_all(from v in __MODULE__, where: v.code == ^invite.code)
      end)

      {:ok, :updated, state, []}
    else
      _ -> denied()
    end
  end

  def start(user, code) do
    with id when is_integer(id) <- Guilds.invite_guild_id(code),
         {:ok, result} <- Server.run(id, {__MODULE__, :start_command, [user, code]}) do
      changed(user)
      {:ok, result}
    else
      nil -> missing()
      error -> error
    end
  end

  def start_command(state, user, code) do
    id = state.guild.id

    if Map.has_key?(state.members, user) do
      {:ok, %{guild_id: id, member: true}, state, []}
    else
      with {:ok, invite} <- allowed(state, user, code),
           channels when channels != [] <- visible(state) do
        now = DateTime.utc_now()
        previous = Repo.get(__MODULE__, user)

        started =
          if previous && previous.code == invite.code && alive?(previous),
            do: previous.started_at,
            else: now

        Repo.insert!(
          %__MODULE__{user_id: user, guild_id: id, code: invite.code, started_at: started},
          conflict_target: :user_id,
          on_conflict: {:replace, [:guild_id, :code, :started_at]}
        )

        selected = Enum.find(channels, &(&1.id == invite.channel_id)) || hd(channels)

        {:ok,
         %{
           guild_id: id,
           channel_id: selected.id,
           started_at_ms: DateTime.to_unix(started, :millisecond)
         }, state, []}
      else
        [] -> denied()
        error -> error
      end
    end
  end

  defp allowed(state, user, code) do
    g = state.guild

    with true <-
           g.visits_enabled and not g.invites_paused and not g.nsfw and not g.content_warning,
         false <- Map.has_key?(state.members, user) or State.banned?(state, user),
         %Invite{guild_id: id, allow_visit: true, vanity: false} = invite when id == g.id <-
           Repo.one(Invite.by_code(code)),
         true <- Invite.usable?(invite, DateTime.utc_now()) do
      {:ok, invite}
    else
      _ -> denied()
    end
  end

  defp alive?(v),
    do: DateTime.compare(DateTime.add(v.started_at, @ttl, :second), DateTime.utc_now()) == :gt

  defp active(state, user) do
    with %__MODULE__{guild_id: id} = v when id == state.guild.id <- Repo.get(__MODULE__, user),
         true <- alive?(v),
         {:ok, _} <- allowed(state, user, v.code) do
      {:ok, v}
    else
      _ -> missing()
    end
  end

  def remove(id, user),
    do: Repo.delete_all(from v in __MODULE__, where: v.guild_id == ^id and v.user_id == ^user)

  def clear(id), do: Repo.delete_all(from v in __MODULE__, where: v.guild_id == ^id)

  def stop(id, user) do
    remove(id, user)
    changed(user)
  end

  def join(id, user), do: Server.run(id, {__MODULE__, :join_command, [user]})

  def join_command(state, user) do
    with {:ok, v} <- active(state, user), do: Commands.join_by_invite(state, user, v.code)
  end

  defp safe?(state, c) do
    parent = state.channels[c.parent_id]

    not c.nsfw and not c.content_warning and
      (is_nil(parent) or
         (not parent.nsfw and not parent.content_warning and Permissions.visitor?(state, parent))) and
      Permissions.visitor?(state, c)
  end

  def previewable?(state, c), do: c.kind in [:text, :news, :voice] and safe?(state, c)

  defp visible(state) do
    state.channels
    |> Map.values()
    |> Enum.filter(&previewable?(state, &1))
    |> Enum.sort_by(&{&1.position, &1.id})
  end

  def access(0, _, _), do: denied()

  def access(id, user, channel),
    do: Server.run(id, {__MODULE__, :access_command, [user, channel]})

  def access_command(state, user, channel) do
    with {:ok, _} <- active(state, user),
         %{kind: k} = c when k in [:text, :news, :voice] <- state.channels[channel],
         true <- safe?(state, c) do
      {:ok, :read, state, []}
    else
      _ -> denied()
    end
  end

  def current(user) do
    with %__MODULE__{} = v <- Repo.get(__MODULE__, user),
         {:ok, view} <- Server.run(v.guild_id, {__MODULE__, :snapshot, [user]}) do
      view
    else
      _ -> nil
    end
  end

  def snapshot(state, user) do
    with {:ok, v} <- active(state, user),
         channels when channels != [] <- visible(state) do
      parents =
        channels
        |> Enum.map(& &1.parent_id)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.map(&Map.fetch!(state.channels, &1))

      role = %{
        State.everyone(state)
        | permissions: Permissions.mask([:view_channel, :read_history])
      }

      view = %{visit: v, guild: state.guild, channels: parents ++ channels, role: role}
      {:ok, view, state, []}
    else
      _ -> missing()
    end
  end

  # Рассылка только сигналов. Доступ и данные проверяются у получателя заново.
  def publish(old, new, events) do
    if old.guild.visits_enabled or new.guild.visits_enabled do
      id = new.guild.id

      for event <- events do
        case event do
          {kind, m, _, _} when kind in [:message_created, :message_updated] ->
            Phoenix.PubSub.broadcast(
              Kitsulan.PubSub,
              topic(id),
              {:visit_message, id, kind, m.channel_id, m.id}
            )

          {:visit_removed, channel, rows} ->
            Phoenix.PubSub.broadcast(
              Kitsulan.PubSub,
              topic(id),
              {:visit_message, id, :messages_deleted, channel, rows}
            )

          {:member_added, _, _} ->
            notify(id)

          {kind, _} when kind in [:structure_version, :ban_added, :guild_deleted] ->
            notify(id)

          _ ->
            :ok
        end
      end
    end
  end

  def notify(id), do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, topic(id), :visit_changed)
end
