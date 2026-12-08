defmodule Kitsulan.Guilds.MemberList do
  @moduledoc """
  Список участников канала (Р76) — процесс на пару «гильдия, правила
  видимости». Каналы с равными правилами (`Permissions.view_rules/2`) делят
  один список; его id — хеш правил (`id/1`).

  Процесс держит упорядоченный список и подписчиков — сессии шлюза.
  Запускает, кормит и останавливает его процесс гильдии
  (`Kitsulan.Guilds.Server`): подписки сессий, гильдию, роли и участников
  после команд, присутствие и профили. За процессом гильдии список следит
  сам и уходит вместе с ним.

  Строки — как у Fluxer: у каждой непустой группы заголовок, за ним её
  участники. Группы по порядку: поднятые роли по позиции (только в сети),
  «в сети», «не в сети»; внутри группы — по имени (ник, отображаемое имя,
  имя пользователя) без учёта регистра. В гильдии больше
  `:gateway, :member_list_offline_limit` участников (1000) группы «не в сети»
  нет.

  Ответ на подписку — сразу. Дальше изменения копятся и уходят не чаще раза
  в 500 мс: подписчику — только те его диапазоны, где строки изменились
  (сверка по хешу строк, сами строки не хранятся). Без подписчиков процесс
  не держит строк и засыпает (`:hibernate`); остановит его процесс гильдии.
  """

  use GenServer, restart: :temporary

  import Ecto.Query

  alias Kitsulan.Guilds.{Member, Permissions, State}
  alias Kitsulan.Identity.User
  alias Kitsulan.{Presence, Repo}

  @supervisor Kitsulan.Guilds.MemberLists
  @flush_ms 500
  @hash_range 4_294_967_296

  @type range :: {non_neg_integer(), non_neg_integer()}
  @type group :: {:role, non_neg_integer()} | :online | :offline
  @type row ::
          {:group, group(), pos_integer()}
          | {:member, Member.t(), User.t(), Presence.t()}

  @typedoc "Что уходит сессии: `{:member_list, guild_id, update}`."
  @type update :: %{
          channel_id: non_neg_integer(),
          list_id: non_neg_integer(),
          member_count: non_neg_integer(),
          online_count: non_neg_integer(),
          groups: [{group(), pos_integer()}],
          syncs: [{range(), [row()]}]
        }

  # * perms — гильдия, роли и участники процесса гильдии: из них права и группы;
  # * users — карточки участников; presences — присутствие тех, кто в сети;
  # * keys — ключи сортировки участников, которым виден канал;
  # * subscribers — сессия → канал, диапазоны, хеши отправленных строк и шапки;
  # * rows, header — посчитанные строки (кортеж) и шапка; nil — пересчитать.
  defstruct [
    :guild_id,
    :list_id,
    :rules,
    perms: %State{},
    users: %{},
    presences: %{},
    keys: %{},
    subscribers: %{},
    rows: nil,
    header: nil,
    timer: nil
  ]

  @doc "id списка по правилам видимости: первые 8 байт SHA-256."
  @spec id([map()]) :: non_neg_integer()
  def id(rules) do
    <<id::unsigned-64, _::binary>> =
      :crypto.hash(:sha256, :erlang.term_to_binary(rules, [:deterministic]))

    id
  end

  @max_ranges 3
  @max_rows 100
  @max_row 100_000

  @doc """
  Диапазоны из кадра клиента: перевёрнутые и за #{@max_row}-й строкой
  отбрасываются, длиннее #{@max_rows} строк — обрезаются, повторы
  схлопываются; остаются первые #{@max_ranges}, по порядку.
  """
  @spec ranges([{non_neg_integer(), non_neg_integer()}]) :: [range()]
  def ranges(pairs) do
    pairs
    |> Enum.filter(fn {first, last} -> first <= last and first <= @max_row end)
    |> Enum.map(fn {first, last} -> {first, min(last, first + @max_rows - 1)} end)
    |> Enum.uniq()
    |> Enum.take(@max_ranges)
    |> Enum.sort()
  end

  @doc "Запуск — из процесса гильдии; `perms` — её гильдия, роли и участники."
  @spec start(pid(), non_neg_integer(), non_neg_integer(), [map()], State.t()) ::
          DynamicSupervisor.on_start_child()
  def start(guild_pid, guild_id, list_id, rules, perms) do
    DynamicSupervisor.start_child(
      @supervisor,
      {__MODULE__, {guild_pid, guild_id, list_id, rules, perms}}
    )
  end

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @doc "Подписка или новые диапазоны; `reset?` — прислать все диапазоны заново."
  def subscribe(list, session, channel_id, ranges, reset?),
    do: GenServer.cast(list, {:subscribe, session, channel_id, ranges, reset?})

  def unsubscribe(list, session), do: GenServer.cast(list, {:unsubscribe, session})

  @doc "Изменились гильдия, роли или участники; `users` — карточки вступивших."
  def parts(list, parts), do: GenServer.cast(list, {:parts, parts})

  @doc "Присутствие участника изменилось (`t:Kitsulan.Presence.t/0`)."
  def presence(list, user_id, presence), do: GenServer.cast(list, {:presence, user_id, presence})
  def user_updated(list, user), do: GenServer.cast(list, {:user_updated, user})
  def stop(list), do: GenServer.cast(list, :stop)

  # --- GenServer ---

  @impl true
  def init({guild_pid, guild_id, list_id, rules, perms}) do
    Process.monitor(guild_pid)

    {:ok, %__MODULE__{guild_id: guild_id, list_id: list_id, rules: rules, perms: perms},
     {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    users =
      Repo.all(
        from u in User,
          join: m in Member,
          on: m.user_id == u.id,
          where: m.guild_id == ^state.guild_id,
          select: u
      )

    presences = online(Map.keys(state.perms.members))
    state = %{state | users: Map.new(users, &{&1.id, &1}), presences: presences}
    {:noreply, members_changed(state)}
  end

  @impl true
  def handle_cast({:subscribe, session, channel_id, ranges, reset?}, state) do
    fresh = %{channel_id: channel_id, ranges: ranges, sent: %{}, header: nil}

    # Другой канал того же списка — у клиента это другой список: всё заново.
    subscriber =
      case Map.fetch(state.subscribers, session) do
        {:ok, %{channel_id: ^channel_id} = old} when not reset? -> %{old | ranges: ranges}
        _ -> fresh
      end

    state = put_in(state.subscribers[session], subscriber) |> computed()
    {:noreply, push(state, session)}
  end

  def handle_cast({:unsubscribe, session}, state) do
    case Map.pop(state.subscribers, session) do
      {nil, _} ->
        {:noreply, state}

      {_, subscribers} when map_size(subscribers) == 0 ->
        if state.timer, do: Process.cancel_timer(state.timer)
        state = %{state | subscribers: %{}, rows: nil, header: nil, timer: nil}
        {:noreply, state, :hibernate}

      {_, subscribers} ->
        {:noreply, %{state | subscribers: subscribers}}
    end
  end

  def handle_cast({:parts, parts}, state) do
    perms = struct(state.perms, Map.take(parts, [:guild, :roles, :members]))
    users = Map.merge(state.users, Map.new(Map.get(parts, :users, []), &{&1.id, &1}))

    # Присутствие не-участника список не принимает: вступившему — текущее, как при загрузке.
    joined =
      for {user_id, _} <- perms.members,
          not Map.has_key?(state.perms.members, user_id),
          do: user_id

    presences = Map.merge(state.presences, online(joined))

    {:noreply, members_changed(%{state | perms: perms, users: users, presences: presences})}
  end

  def handle_cast({:presence, user_id, {status, _mobile, _custom} = presence}, state) do
    if Map.has_key?(state.perms.members, user_id) do
      presences =
        if status == :offline,
          do: Map.delete(state.presences, user_id),
          else: Map.put(state.presences, user_id, presence)

      state = %{state | presences: presences}
      {:noreply, if(Map.has_key?(state.keys, user_id), do: changed(state), else: state)}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:user_updated, user}, state) do
    if Map.has_key?(state.users, user.id) do
      state = put_in(state.users[user.id], user)

      state =
        if Map.has_key?(state.keys, user.id),
          do: changed(put_in(state.keys[user.id], sort_key(state.perms.members[user.id], user))),
          else: state

      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  def handle_cast(:stop, state), do: {:stop, :normal, state}

  @impl true
  # Таймер, отменённый уходом последнего подписчика, мог успеть сработать.
  def handle_info(:flush, %{subscribers: subscribers} = state) when map_size(subscribers) == 0,
    do: {:noreply, %{state | timer: nil}}

  def handle_info(:flush, state) do
    state = computed(%{state | timer: nil})
    state = Enum.reduce(Map.keys(state.subscribers), state, &push(&2, &1))
    {:noreply, state}
  end

  # Процесс гильдии ушёл — список без хозяина не нужен.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:stop, :normal, state}

  # --- Состав и порядок ---

  # Гильдия, роли или участники изменились: кому виден канал, ключи сортировки.
  defp members_changed(state) do
    members = state.perms.members
    missing = for {user_id, _} <- members, not Map.has_key?(state.users, user_id), do: user_id

    users =
      if missing == [],
        do: state.users,
        else: Map.merge(state.users, load_users(missing))

    users = Map.take(users, Map.keys(members))

    keys =
      for {user_id, member} <- members,
          Map.has_key?(users, user_id),
          Permissions.views?(state.perms, user_id, state.rules),
          into: %{},
          do: {user_id, sort_key(member, users[user_id])}

    changed(%{
      state
      | users: users,
        keys: keys,
        presences: Map.take(state.presences, Map.keys(members))
    })
  end

  # Присутствие тех из `user_ids`, кто в сети.
  defp online(user_ids) do
    for user_id <- user_ids,
        (presence = Presence.current(user_id)) |> elem(0) != :offline,
        into: %{},
        do: {user_id, presence}
  end

  defp load_users(ids),
    do: Repo.all(from u in User, where: u.id in ^ids) |> Map.new(&{&1.id, &1})

  defp sort_key(member, user) do
    name = Enum.find([member.nickname, user.display_name], user.username, &(&1 not in [nil, ""]))
    {String.downcase(name), user.id}
  end

  # Строки устарели; подписчикам — после паузы.
  defp changed(state) do
    state = %{state | rows: nil, header: nil}

    if state.timer == nil and map_size(state.subscribers) > 0,
      do: %{state | timer: Process.send_after(self(), :flush, @flush_ms)},
      else: state
  end

  defp computed(%{rows: nil} = state) do
    members = state.perms.members
    hoisted = hoisted(state.perms)

    by_group =
      state.keys
      |> Enum.group_by(fn {user_id, _key} ->
        group(members[user_id], status(state, user_id), hoisted)
      end)

    order = Enum.map(hoisted, &{:role, elem(&1, 0)}) ++ [:online | offline_group(state)]

    groups =
      for group <- order, entries = Map.get(by_group, group, []), entries != [] do
        {group, entries |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0))}
      end

    rows =
      Enum.flat_map(groups, fn {group, user_ids} ->
        [
          {:group, group, length(user_ids)}
          | Enum.map(user_ids, fn user_id ->
              {:member, members[user_id], state.users[user_id],
               Map.get(state.presences, user_id, {:offline, false, nil})}
            end)
        ]
      end)

    online = Enum.count(state.keys, fn {user_id, _} -> Map.has_key?(state.presences, user_id) end)
    header = {map_size(state.keys), online, Enum.map(groups, fn {g, ids} -> {g, length(ids)} end)}
    %{state | rows: List.to_tuple(rows), header: header}
  end

  defp computed(state), do: state

  defp status(state, user_id) do
    case Map.fetch(state.presences, user_id) do
      {:ok, {status, _mobile, _custom}} -> status
      :error -> :offline
    end
  end

  # В большой гильдии «не в сети» не показывается (как у Discord): строк было бы
  # больше, чем стоит держать и слать; счётчики его всё равно учитывают.
  defp offline_group(state) do
    limit =
      Application.get_env(:kitsulan, :gateway, [])
      |> Keyword.get(:member_list_offline_limit, 1_000)

    if map_size(state.perms.members) > limit, do: [], else: [:offline]
  end

  # Поднятые роли сверху вниз: {role_id, позиция}. @everyone не поднимается.
  defp hoisted(%State{guild: guild, roles: roles}) do
    for {id, role} <- roles, role.hoist, id != guild.id do
      {id, role.position}
    end
    |> Enum.sort_by(fn {id, position} -> {-position, id} end)
  end

  defp group(_member, :offline, _hoisted), do: :offline

  defp group(member, _status, hoisted) do
    case Enum.find(hoisted, fn {id, _} -> id in member.role_ids end) do
      {id, _} -> {:role, id}
      nil -> :online
    end
  end

  # --- Подписчикам ---

  # Подписчику — его диапазоны, где строки изменились, и шапка, если иная.
  defp push(state, session) do
    subscriber = state.subscribers[session]

    {syncs, sent} =
      Enum.reduce(subscriber.ranges, {[], %{}}, fn range, {syncs, sent} ->
        rows = slice(state.rows, range)
        hash = :erlang.phash2(rows, @hash_range)
        sent = Map.put(sent, range, hash)

        if Map.get(subscriber.sent, range) == hash,
          do: {syncs, sent},
          else: {[{range, rows} | syncs], sent}
      end)

    if syncs != [] or subscriber.header != state.header do
      {members, online, groups} = state.header

      send(
        session,
        {:member_list, state.guild_id,
         %{
           channel_id: subscriber.channel_id,
           list_id: state.list_id,
           member_count: members,
           online_count: online,
           groups: groups,
           syncs: Enum.reverse(syncs)
         }}
      )
    end

    put_in(state.subscribers[session], %{subscriber | sent: sent, header: state.header})
  end

  defp slice(rows, {first, last}) do
    last = min(last, tuple_size(rows) - 1)
    if first > last, do: [], else: for(i <- first..last//1, do: elem(rows, i))
  end
end
