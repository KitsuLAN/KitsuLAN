defmodule Kitsulan.Guilds.State do
  @moduledoc """
  Состояние гильдии в её процессе: структура, роли, каналы с
  переопределениями, участники с ролями, баны. Из него считаются права без
  запросов к базе. Загружается один раз при старте процесса, дальше меняется
  вместе с базой — писатель у гильдии один.
  """

  import Ecto.Query

  alias Kitsulan.Guilds.{Ban, Channel, Guild, Member, Overwrite, Role}
  alias Kitsulan.Repo

  @type t :: %__MODULE__{
          guild: Guild.t(),
          roles: %{non_neg_integer() => Role.t()},
          channels: %{non_neg_integer() => Channel.t()},
          members: %{non_neg_integer() => Member.t()},
          bans: MapSet.t(non_neg_integer()),
          sessions: %{pid() => non_neg_integer()},
          online: MapSet.t(non_neg_integer()),
          watchers: %{pid() => MapSet.t(non_neg_integer())},
          typing: %{{non_neg_integer(), non_neg_integer()} => integer()},
          counts_sent: {non_neg_integer(), non_neg_integer()} | nil,
          counts_timer: reference() | nil
        }

  # Поля ниже `bans` — состояние времени работы, их ведёт процесс гильдии,
  # команды их не трогают:
  # * sessions — сессии шлюза участников, подписанные на гильдию (pid → user_id);
  # * online — участники в сети (Kitsulan.Presence);
  # * watchers — за чьим присутствием следит сессия в большой гильдии (WatchPresence);
  # * typing — когда участник последний раз «печатал» в канале (глушение повторов);
  # * counts_sent, counts_timer — последние разосланные счётчики и таймер рассылки.
  defstruct [
    :guild,
    roles: %{},
    channels: %{},
    members: %{},
    bans: MapSet.new(),
    sessions: %{},
    online: MapSet.new(),
    watchers: %{},
    typing: %{},
    counts_sent: nil,
    counts_timer: nil
  ]

  @spec load(non_neg_integer()) :: {:ok, t()} | :not_found
  def load(guild_id) do
    case Repo.get(Guild, guild_id) do
      nil -> :not_found
      guild -> {:ok, load_parts(guild)}
    end
  end

  defp load_parts(guild) do
    id = guild.id

    overwrites =
      Repo.all(
        from o in Overwrite,
          join: c in Channel,
          on: c.id == o.channel_id,
          where: c.guild_id == ^id
      )
      |> Enum.group_by(& &1.channel_id)

    member_roles =
      Repo.all(
        from mr in "member_roles", where: mr.guild_id == ^id, select: {mr.user_id, mr.role_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    %__MODULE__{
      guild: guild,
      roles: Repo.all(from r in Role, where: r.guild_id == ^id) |> Map.new(&{&1.id, &1}),
      channels:
        Repo.all(from c in Channel, where: c.guild_id == ^id)
        |> Map.new(&{&1.id, %{&1 | overwrites: Map.get(overwrites, &1.id, [])}}),
      members:
        Repo.all(from m in Member, where: m.guild_id == ^id)
        |> Map.new(&{&1.user_id, %{&1 | role_ids: Map.get(member_roles, &1.user_id, [])}}),
      bans: Repo.all(from b in Ban, where: b.guild_id == ^id, select: b.user_id) |> MapSet.new()
    }
  end

  @spec everyone(t()) :: Role.t()
  def everyone(%__MODULE__{guild: guild, roles: roles}), do: Map.fetch!(roles, guild.id)
end
