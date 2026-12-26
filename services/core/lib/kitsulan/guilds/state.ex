defmodule Kitsulan.Guilds.State do
  @moduledoc """
  Состояние гильдии в её процессе: структура, роли, каналы с
  переопределениями, участники с ролями, баны. Из него считаются права без
  запросов к базе. Загружается один раз при старте процесса, дальше меняется
  вместе с базой — писатель у гильдии один.
  """

  import Ecto.Query

  alias Kitsulan.Guilds.{Ban, Channel, Guild, Lobby, Member, Overwrite, Role}
  alias Kitsulan.Page.V1, as: P
  alias Kitsulan.Repo
  alias Kitsulan.Settings.NotificationSetting

  @type mention_filter :: %{everyone: boolean(), roles: boolean()}

  @type t :: %__MODULE__{
          guild: Guild.t(),
          roles: %{non_neg_integer() => Role.t()},
          emojis: %{non_neg_integer() => Kitsulan.Guilds.Emoji.t()},
          stickers: %{non_neg_integer() => Kitsulan.Guilds.Sticker.t()},
          channels: %{non_neg_integer() => Channel.t()},
          threads: %{non_neg_integer() => Kitsulan.Threads.Thread.t()},
          members: %{non_neg_integer() => Member.t()},
          bans: %{non_neg_integer() => non_neg_integer() | nil},
          mention_filters: %{non_neg_integer() => mention_filter()},
          lobby: %{version: non_neg_integer(), page: P.Page.t()},
          sessions: %{pid() => non_neg_integer()},
          online: MapSet.t(non_neg_integer()),
          watchers: %{pid() => MapSet.t(non_neg_integer())},
          typing: %{{non_neg_integer(), non_neg_integer()} => integer()},
          counts_sent: {non_neg_integer(), non_neg_integer()} | nil,
          counts_timer: reference() | nil,
          last_sent: %{{non_neg_integer(), non_neg_integer()} => integer()},
          published: %{term() => [integer()]},
          member_lists: %{pid() => map()},
          thread_subs: %{pid() => %{active: boolean(), member_lists: [non_neg_integer()]}},
          lists: %{non_neg_integer() => map()},
          voice: Kitsulan.Voice.Connections.t()
        }

  # mention_filters — кто из участников отключил @everyone или упоминания ролей
  # (Р45): так счётчик упоминаний не ходит за настройками в базу. Только
  # участники с отключённым, остальные — по умолчанию.
  #
  # lobby — лобби сообщества (Ш5.4в2, Р169): версия и страница; версия 0 —
  # лобби не настраивали. Писатель у него — процесс сообщества.
  #
  # threads — активные ветки (Р360) с участниками; архивные — в базе. В структуру (Р86) не входят.
  #
  # Поля ниже `mention_filters` — состояние времени работы, их ведёт процесс гильдии,
  # команды их не трогают:
  # * sessions — сессии шлюза участников, подписанные на гильдию (pid → user_id);
  # * online — участники в сети (Kitsulan.Presence);
  # * watchers — за чьим присутствием следит сессия в большой гильдии (WatchPresence);
  # * typing — когда участник последний раз «печатал» в канале (глушение повторов);
  # * counts_sent, counts_timer — последние разосланные счётчики и таймер рассылки;
  # * last_sent — когда участник последний раз писал в канал с медленным
  #   режимом (Р44); перезапуск процесса гильдии его сбрасывает;
  # * published — когда публиковали в новостном канале (`{:channel, id}`) и правили опубликованное
  #   (`{:message, канал, id}`) за последний час (Р359, `Kitsulan.News.Commands`); перезапуск сбрасывает;
  # * member_lists — на какой список участников подписана сессия:
  #   pid → %{list_id, channel_id, ranges, row_ops} (Р76, построчно — Р372);
  # * lists — запущенные списки участников: list_id → %{pid, ref, idle};
  # * thread_subs — подписка сессии на ветки сообщества (Р360, `SubscribeThreads`): все видимые активные
  #   ветки (`active`) и чьи списки участников ей нужны;
  # * voice — голосовые подключения (Ш7, Р258; `Kitsulan.Voice.Connections`).
  defstruct [
    :guild,
    roles: %{},
    emojis: %{},
    stickers: %{},
    channels: %{},
    threads: %{},
    members: %{},
    bans: %{},
    mention_filters: %{},
    lobby: %{version: 0, page: %P.Page{}},
    sessions: %{},
    online: MapSet.new(),
    watchers: %{},
    typing: %{},
    counts_sent: nil,
    counts_timer: nil,
    last_sent: %{},
    published: %{},
    member_lists: %{},
    thread_subs: %{},
    lists: %{},
    voice: %Kitsulan.Voice.Connections{}
  ]

  @doc """
  Следующая версия структуры сообщества (Р86); вызывать в транзакции
  изменения структуры (`Kitsulan.Guilds.Server.run_structure/2`).
  """
  @spec bump_version!(t()) :: t()
  def bump_version!(%__MODULE__{guild: guild} = state) do
    {1, [version]} =
      Repo.update_all(from(g in Guild, where: g.id == ^guild.id, select: g.version),
        inc: [version: 1]
      )

    %{state | guild: %{guild | version: version}}
  end

  @spec load(non_neg_integer()) :: {:ok, t()} | :not_found
  def load(guild_id) do
    case Repo.get(Guild, guild_id) do
      nil -> :not_found
      # Удалено мягко (REVIEW_db.md § 7.3): строку ещё не стёрла уборка.
      %Guild{deleted_at: %DateTime{}} -> :not_found
      guild -> {:ok, load_parts(guild)}
    end
  end

  defp load_parts(guild) do
    id = guild.id

    listed =
      Repo.exists?(
        from d in Kitsulan.Guilds.Directory, where: d.guild_id == ^id and d.status == :approved
      )

    guild = %{guild | media_filter_required: listed}

    overwrites =
      Repo.all(
        from o in Overwrite,
          join: c in Channel,
          on: c.id == o.channel_id,
          where: c.guild_id == ^id and is_nil(c.deleted_at)
      )
      |> Enum.group_by(& &1.channel_id)

    member_roles =
      Repo.all(
        from mr in "member_roles", where: mr.guild_id == ^id, select: {mr.user_id, mr.role_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    timeouts = Kitsulan.Guilds.Timeouts.load(id)
    second_factor = Kitsulan.Guilds.TwoFactor.holders(id)

    %__MODULE__{
      guild: guild,
      roles: Repo.all(from r in Role, where: r.guild_id == ^id) |> Map.new(&{&1.id, &1}),
      emojis:
        Repo.all(from e in Kitsulan.Guilds.Emoji, where: e.guild_id == ^id)
        |> Map.new(&{&1.id, &1}),
      stickers:
        Repo.all(from s in Kitsulan.Guilds.Sticker, where: s.guild_id == ^id)
        |> Map.new(&{&1.id, &1}),
      channels:
        Repo.all(from c in Channel, where: c.guild_id == ^id and is_nil(c.deleted_at))
        |> Map.new(&{&1.id, %{&1 | overwrites: Map.get(overwrites, &1.id, [])}}),
      members:
        Repo.all(from m in Member, where: m.guild_id == ^id)
        |> Map.new(
          &{&1.user_id,
           %{
             &1
             | role_ids: Map.get(member_roles, &1.user_id, []),
               timeout_until_ms: Map.get(timeouts, &1.user_id, 0),
               second_factor: MapSet.member?(second_factor, &1.user_id)
           }}
        ),
      bans:
        Repo.all(
          from b in Ban,
            where:
              b.guild_id == ^id and (is_nil(b.expires_at) or b.expires_at > ^DateTime.utc_now()),
            select: {b.user_id, b.expires_at}
        )
        |> Map.new(fn {user_id, until} ->
          {user_id, until && DateTime.to_unix(until, :millisecond)}
        end),
      mention_filters:
        Repo.all(
          from s in NotificationSetting,
            where: s.guild_id == ^id and is_nil(s.channel_id),
            where: s.suppress_everyone or s.suppress_roles
        )
        |> Map.new(&{&1.user_id, %{everyone: &1.suppress_everyone, roles: &1.suppress_roles}}),
      lobby: load_lobby(id),
      threads: Kitsulan.Threads.load_active(id)
    }
  end

  defp load_lobby(guild_id) do
    case Repo.get(Lobby, guild_id) do
      nil -> %{version: 0, page: %P.Page{}}
      row -> %{version: row.version, page: P.Page.decode(row.page)}
    end
  end

  @no_filter %{everyone: false, roles: false}

  @doc "Что участник отключил в упоминаниях гильдии (Р45)."
  @spec mention_filter(t(), non_neg_integer()) :: mention_filter()
  def mention_filter(%__MODULE__{mention_filters: filters}, user_id),
    do: Map.get(filters, user_id, @no_filter)

  @doc "Обновить фильтр упоминаний участника; ничего не отключено — запись не нужна."
  @spec put_mention_filter(t(), non_neg_integer(), mention_filter()) :: t()
  def put_mention_filter(%__MODULE__{} = state, user_id, @no_filter),
    do: %{state | mention_filters: Map.delete(state.mention_filters, user_id)}

  def put_mention_filter(%__MODULE__{} = state, user_id, filter),
    do: %{state | mention_filters: Map.put(state.mention_filters, user_id, filter)}

  @doc "Забанен ли человек: бан есть и не истёк (паритет 2.2: бан на срок)."
  @spec banned?(t(), non_neg_integer()) :: boolean()
  def banned?(%__MODULE__{bans: bans}, user_id) do
    case Map.fetch(bans, user_id) do
      {:ok, nil} -> true
      {:ok, until} -> until > System.os_time(:millisecond)
      :error -> false
    end
  end

  @spec everyone(t()) :: Role.t()
  def everyone(%__MODULE__{guild: guild, roles: roles}), do: Map.fetch!(roles, guild.id)
end
