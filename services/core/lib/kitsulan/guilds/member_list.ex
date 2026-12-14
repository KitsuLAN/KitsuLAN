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

  Подписчику, который понимает построчные изменения (`row_ops`, Р372), — окно
  версиями, как у Fluxer: каждый пересчёт строк — новая версия; подписчику —
  изменения от версии, что у него, к текущей. Процесс держит строки версий,
  которые есть у подписчиков (строки общие — память на кортеж). Разница —
  в два хода: по всему списку — какие строки удалить и вставить (остальные
  стоят в прежнем порядке — наибольшая возрастающая последовательность),
  затем эти изменения проигрываются на окне подписчика так же, как их
  применит клиент, и строки окна, что разошлись с нужными (съехали в окно,
  изменились), заменяются. Изменений слишком много — окно целиком.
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
          optional(:version) => pos_integer(),
          optional(:base) => pos_integer() | nil,
          optional(:ops) => [op()],
          optional(:ranges) => [range()],
          channel_id: non_neg_integer(),
          list_id: non_neg_integer(),
          member_count: non_neg_integer(),
          online_count: non_neg_integer(),
          groups: [{group(), pos_integer()}],
          syncs: [{range(), [row()]}]
        }

  @typedoc "Изменение строки окна (Р372); `row` вставки `nil` — строка окну не нужна."
  @type op ::
          {:insert, non_neg_integer(), row() | nil}
          | {:update, non_neg_integer(), row()}
          | {:delete, non_neg_integer()}

  # * perms — гильдия, роли и участники процесса гильдии: из них права и группы;
  # * users — карточки участников; presences — присутствие тех, кто в сети;
  # * keys — ключи сортировки участников, которым виден канал;
  # * subscribers — сессия → канал, диапазоны, хеши отправленных строк и шапки;
  #   у подписчика с `row_ops` — ещё диапазоны его окна, версия у клиента и
  #   версия строк, с которой окно клиента совпадает (`seen`, Р372);
  # * rows, header — посчитанные строки (кортеж) и шапка; nil — пересчитать;
  # * version — номер пересчёта строк; bases — строки версий `seen`
  #   подписчиков; moves — разница от версии к текущей (на один пересчёт).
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
    timer: nil,
    version: 0,
    bases: %{},
    moves: %{}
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

  @doc """
  Подписка или новые диапазоны; `reset?` — прислать все диапазоны заново.
  `row_ops` — подписчик понимает построчные изменения (Р372).
  """
  def subscribe(list, session, channel_id, ranges, reset?, row_ops \\ false),
    do: GenServer.cast(list, {:subscribe, session, channel_id, ranges, reset?, row_ops})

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
  def handle_cast({:subscribe, session, channel_id, ranges, reset?, row_ops}, state) do
    fresh = %{
      channel_id: channel_id,
      ranges: ranges,
      sent: %{},
      header: nil,
      row_ops: row_ops,
      version: nil,
      seen: nil,
      window: []
    }

    # Другой канал того же списка — у клиента это другой список: всё заново. Тот
    # же канал и те же диапазоны ещё раз от клиента с `row_ops` — он просит окно
    # целиком: разошёлся с ядром или переподключился (Р372).
    subscriber =
      case Map.fetch(state.subscribers, session) do
        {:ok, %{channel_id: ^channel_id, row_ops: ^row_ops} = old} when not reset? ->
          if row_ops and old.ranges == ranges, do: fresh, else: %{old | ranges: ranges}

        _ ->
          fresh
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

        state = %{
          state
          | subscribers: %{},
            rows: nil,
            header: nil,
            timer: nil,
            bases: %{},
            moves: %{}
        }

        {:noreply, state, :hibernate}

      {_, subscribers} ->
        {:noreply, forget_bases(%{state | subscribers: subscribers})}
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
    {:noreply, forget_bases(state)}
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
    %{state | rows: List.to_tuple(rows), header: header, version: state.version + 1, moves: %{}}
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
      {id, role.hoist_position || role.position}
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
    case state.subscribers[session] do
      %{row_ops: true} = subscriber -> push_rows(state, session, subscriber)
      subscriber -> push_ranges(state, session, subscriber)
    end
  end

  defp push_ranges(state, session, subscriber) do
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

  # --- Построчно (Р372) ---

  # Удалений и вставок по всему списку больше — окно целиком: пересчёт с ними
  # дороже, а кадр выйдет не меньше окна.
  @max_moves 64
  # Изменений окна больше — тоже окно целиком.
  @max_ops 100

  defp push_rows(state, session, subscriber) do
    window = window(subscriber.ranges)
    seen = subscriber.seen

    cond do
      seen == nil or not Map.has_key?(state.bases, seen) ->
        send_window(state, session, subscriber, window)

      seen == state.version and window == subscriber.window and
          subscriber.header == state.header ->
        state

      true ->
        {moves, state} = moves(state, seen)

        with {:ok, ops} <- moves,
             {:ok, ops, syncs} <- window_ops(state, subscriber, window, ops) do
          if ops == [] and syncs == [] and subscriber.header == state.header and
               window == subscriber.window do
            # Окну клиента нечего менять — оно совпадает с текущими строками:
            # следующая разница — от них, а не от строк старой версии, иначе
            # перемещения вне окна копились бы до окна целиком.
            subscriber = %{subscriber | seen: state.version}
            state = put_in(state.subscribers[session], subscriber)
            %{state | bases: Map.put(state.bases, state.version, state.rows)}
          else
            send_rows(state, session, subscriber, window, subscriber.version, ops, syncs)
          end
        else
          :full -> send_window(state, session, subscriber, window)
        end
    end
  end

  # Окно целиком: строки всех диапазонов, без `base`.
  defp send_window(state, session, subscriber, window) do
    syncs = for range <- window, do: {range, slice(state.rows, range)}
    send_rows(state, session, subscriber, window, nil, [], syncs)
  end

  defp send_rows(state, session, subscriber, window, base, ops, syncs) do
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
         syncs: syncs,
         version: state.version,
         base: base,
         ops: ops,
         ranges: window
       }}
    )

    subscriber = %{
      subscriber
      | version: state.version,
        seen: state.version,
        window: window,
        header: state.header
    }

    state = put_in(state.subscribers[session], subscriber)
    %{state | bases: Map.put(state.bases, state.version, state.rows)}
  end

  # Строки версий, которых больше нет ни у одного подписчика, не нужны.
  defp forget_bases(state) do
    held =
      for {_, %{row_ops: true, seen: v}} <- state.subscribers,
          v != nil,
          into: %{},
          do: {v, true}

    %{state | bases: Map.filter(state.bases, fn {v, _} -> Map.has_key?(held, v) end)}
  end

  # Диапазоны окна по возрастанию и без пересечений: так их ждёт клиент.
  defp window(ranges) do
    ranges
    |> Enum.sort()
    |> Enum.reduce([], fn
      {first, last}, [{_, prev} | _] = acc when first <= prev ->
        if last > prev, do: [{prev + 1, last} | acc], else: acc

      range, acc ->
        [range | acc]
    end)
    |> Enum.reverse()
  end

  # Удаления и вставки по всему списку от версии `base` к текущей — одна
  # разница на всех подписчиков с этой версией.
  defp moves(state, base) do
    case Map.fetch(state.moves, base) do
      {:ok, moves} ->
        {moves, state}

      :error ->
        moves = list_moves(state.bases[base], state.rows)
        {moves, put_in(state.moves[base], moves)}
    end
  end

  defp list_moves(same, same), do: {:ok, []}

  defp list_moves(old, new) do
    old_ids = for row <- Tuple.to_list(old), do: identity(row)

    new_index =
      new
      |> Tuple.to_list()
      |> Enum.with_index()
      |> Map.new(fn {row, j} -> {identity(row), j} end)

    pairs =
      for {id, i} <- Enum.with_index(old_ids), j = Map.get(new_index, id), j != nil, do: {i, j}

    kept = increasing(pairs)
    kept_old = MapSet.new(kept, &elem(&1, 0))
    kept_new = MapSet.new(kept, &elem(&1, 1))
    removed = for i <- (tuple_size(old) - 1)..0//-1, not MapSet.member?(kept_old, i), do: i
    added = for j <- 0..(tuple_size(new) - 1)//1, not MapSet.member?(kept_new, j), do: j

    if length(removed) + length(added) > @max_moves do
      :full
    else
      # Удаления — снизу вверх: номера выше удалённой строки не съезжают. Вставки —
      # сверху вниз: строки выше уже на своих местах.
      {:ok, Enum.map(removed, &{:delete, &1}) ++ Enum.map(added, &{:insert, &1, elem(new, &1)})}
    end
  end

  defp identity({:group, group, _count}), do: {:group, group}
  defp identity({:member, member, _user, _presence}), do: {:member, member.user_id}

  # Наибольшая подпоследовательность пар `{i, j}` (по возрастанию `i`) с
  # возрастающим `j` — строки, что стоят в прежнем порядке. Терпеливая
  # сортировка: O(n log n).
  defp increasing(pairs) do
    {tails, size, prev} =
      Enum.reduce(pairs, {%{}, 0, %{}}, fn {_i, j} = pair, {tails, size, prev} ->
        pos = first_not_below(tails, 0, size, j)
        prev = if pos > 0, do: Map.put(prev, pair, tails[pos - 1]), else: prev
        {Map.put(tails, pos, pair), max(size, pos + 1), prev}
      end)

    if size == 0, do: [], else: chain(tails[size - 1], prev, [])
  end

  defp first_not_below(_tails, low, high, _j) when low >= high, do: low

  defp first_not_below(tails, low, high, j) do
    middle = div(low + high, 2)
    {_, at} = tails[middle]

    if at < j,
      do: first_not_below(tails, middle + 1, high, j),
      else: first_not_below(tails, low, middle, j)
  end

  defp chain(nil, _prev, acc), do: acc
  defp chain(pair, prev, acc), do: chain(Map.get(prev, pair), prev, [pair | acc])

  # Изменения окна подписчика: удаления и вставки списка проигрываются на его
  # окне, как их применит клиент (нужные окну — в кадр), потом строки, что
  # разошлись с текущими, заменяются; диапазоны, которых в окне не было, —
  # целиком (`syncs`).
  defp window_ops(state, subscriber, window, moves) do
    old = state.bases[subscriber.seen]

    entries =
      for {first, last} <- subscriber.window,
          i <- first..min(last, tuple_size(old) - 1)//1,
          do: {i, {:row, elem(old, i)}}

    {entries, sent, _} =
      Enum.reduce(moves, {entries, [], 0}, fn move, {entries, sent, n} ->
        if touches?(move, entries, window) do
          {apply_move(entries, move, n), [move | sent], n + 1}
        else
          {entries, sent, n}
        end
      end)

    sent = Enum.reverse(sent)
    kept = Enum.filter(window, &(&1 in subscriber.window))
    synced = window -- kept
    at = Map.new(entries)

    # Вставка, что осталась в окне, несёт строку; ушедшая из окна — пустая.
    {fill, updates} =
      for {first, last} <- kept,
          i <- first..min(last, tuple_size(state.rows) - 1)//1,
          reduce: {%{}, []} do
        {fill, updates} ->
          row = elem(state.rows, i)

          case Map.get(at, i) do
            {:inserted, n} -> {Map.put(fill, n, row), updates}
            {:row, ^row} -> {fill, updates}
            _ -> {fill, [{:update, i, row} | updates]}
          end
      end

    ops =
      sent
      |> Enum.with_index()
      |> Enum.map(fn
        {{:insert, j, _row}, n} -> {:insert, j, Map.get(fill, n)}
        {{:delete, i}, _n} -> {:delete, i}
      end)

    ops = ops ++ Enum.reverse(updates)

    if length(ops) > @max_ops,
      do: :full,
      else: {:ok, ops, for(range <- synced, do: {range, slice(state.rows, range)})}
  end

  # Изменение нужно окну, если сдвигает его строки или вставляет строку в него.
  defp touches?({:delete, i}, entries, _window), do: Enum.any?(entries, fn {at, _} -> at >= i end)

  defp touches?({:insert, j, _row}, entries, window),
    do: Enum.any?(entries, fn {at, _} -> at >= j end) or in_window?(j, window)

  defp in_window?(i, window),
    do: Enum.any?(window, fn {first, last} -> i >= first and i <= last end)

  # Как у клиента (`MemberListOrdered.applyOp`): строки по номерам, удаление и
  # вставка сдвигают те, что ниже.
  defp apply_move(entries, {:delete, i}, _n) do
    for {at, value} <- entries, at != i, do: {if(at > i, do: at - 1, else: at), value}
  end

  defp apply_move(entries, {:insert, j, _row}, n) do
    shifted = for {at, value} <- entries, do: {if(at >= j, do: at + 1, else: at), value}
    Enum.sort([{j, {:inserted, n}} | shifted])
  end
end
