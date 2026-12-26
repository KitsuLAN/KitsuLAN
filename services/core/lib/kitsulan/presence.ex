defmodule Kitsulan.Presence do
  @moduledoc """
  Присутствие пользователей (Р21). Статус — у пользователя, не у гильдии и
  не у устройства: действует последний явно выставленный статус среди его
  подключённых сессий; подключённых нет — `:offline`. «С телефона» (29.11) —
  все подключённые сессии с телефона: значок телефона, как в Discord.
  Статус-текст (Р293) — из настроек аккаунта: его говорят сессии с версией
  настроек, действует новейший. У «не в сети» и невидимки его нет.

  Кластер ядра (Р342): сессии человека могут жить на разных узлах. Каждый узел отмечает свои сессии в
  `Kitsulan.Presence.Tracker` (Phoenix.Tracker): статус, когда выставлен, с телефона ли, статус-текст с
  версией настроек. Tracker копирует отметки на все узлы и сам снимает сессии упавшего узла. Итог
  считается на каждом узле из этих отметок и читается из ETS без блокировок (`status/1`); рассылает его
  процессам сообществ только узел-владелец человека (`Kitsulan.Cluster.owner/1`), чтобы не по разу на
  узел. Один узел — он и владелец.

  «Не в сети» — не сразу (Р354): сессий у человека не осталось, а присутствие держится ещё паузу
  (`:presence_offline_grace_ms`, 15 с) — копию ядра обновили, сеть мигнула, человек переподключается.
  Вернулся за паузу — для других ничего не менялось. Невидимка (статус «не в сети» от подключённой
  сессии) — сразу.
  """

  use GenServer

  alias Kitsulan.{Cluster, Guilds}
  alias Kitsulan.Settings.CustomStatus

  @table __MODULE__
  @tracker Kitsulan.Presence.Tracker
  @topic "presence"

  @type status :: :online | :idle | :do_not_disturb | :offline

  @typedoc """
  Присутствие, как его видят другие: статус, с телефона ли, статус-текст. Погасший по сроку
  статус-текст здесь остаётся — его не отдаёт ядро на выходе (`CustomStatus.live/1`).
  """
  @type t :: {status(), boolean(), CustomStatus.t() | nil}

  @typedoc "Статус-текст из настроек и версия настроек (`Kitsulan.Settings.custom_status/1`)."
  @type custom :: {CustomStatus.t() | nil, non_neg_integer()}

  @offline {:offline, false, nil}
  @offline_grace_ms 15_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Присутствие пользователя; нет ни одной подключённой сессии — «не в сети»."
  @spec current(non_neg_integer()) :: t()
  def current(user_id) do
    case :ets.lookup(@table, user_id) do
      [{^user_id, status, mobile, custom}] -> {status, mobile, custom}
      [] -> @offline
    end
  end

  @doc """
  Есть ли у человека подключённая сессия — на любом узле, невидимка тоже (временное членство, паритет 2.2).
  Пауза «не в сети» сюда не входит: сессий нет — нет.
  """
  @spec connected?(non_neg_integer()) :: boolean()
  def connected?(user_id), do: sessions(user_id) != []

  @doc "Статус пользователя; нет ни одной подключённой сессии — `:offline`."
  @spec status(non_neg_integer()) :: status()
  def status(user_id), do: elem(current(user_id), 0)

  @doc "Все подключённые сессии пользователя — с телефона; не в сети — `false`."
  @spec mobile?(non_neg_integer()) :: boolean()
  def mobile?(user_id), do: elem(current(user_id), 1)

  @doc """
  Статус сессии, с телефона ли она и статус-текст, который она знает из
  настроек. `:offline` от подключённой сессии — «невидимка»; сессия без
  соединения снимает свой статус через `disconnect/2`. Сессия — этого узла.
  """
  @spec set(non_neg_integer(), pid(), status(), boolean(), custom()) :: :ok
  def set(user_id, session, status, mobile \\ false, custom \\ {nil, 0}),
    do: GenServer.call(__MODULE__, {:set, user_id, session, status, mobile, custom})

  @doc """
  Настройки изменились — статус-текст из них. Статус сессии не трогает; не в
  сети — не нужен: сессия скажет его в `set/5`.
  """
  @spec put_custom_status(non_neg_integer(), custom()) :: :ok
  def put_custom_status(user_id, custom),
    do: GenServer.call(__MODULE__, {:custom_status, user_id, custom})

  @doc "Отметки присутствия сессий этого узла (Р355): новая копия сверяет с ними, всё ли получила."
  @spec local_count() :: non_neg_integer()
  def local_count, do: count_from(node())

  @doc "Отметки присутствия сессий узла `node`, которые видны здесь."
  @spec count_from(node()) :: non_neg_integer()
  def count_from(node),
    do:
      @tracker
      |> Phoenix.Tracker.list(@topic)
      |> Enum.count(fn {_key, meta} -> meta[:node] == node end)

  @doc "Соединение сессии оборвалось — её статус больше не в счёт (до `set/3` после Resume)."
  @spec disconnect(non_neg_integer(), pid()) :: :ok
  def disconnect(user_id, session),
    do: GenServer.call(__MODULE__, {:disconnect, user_id, session})

  # --- GenServer ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])

    # Ждут конца паузы перед «не в сети»: пользователь → таймер.
    {:ok, %{}}
  end

  @impl true
  def handle_call({:set, user_id, session, status, mobile, {custom, version}}, _from, state) do
    {custom, version} = newest({custom, version}, known_custom(user_id, session))

    # `node` — чья отметка: по ним новая копия сверяет, всё ли получила от соседей (Р355).
    meta = %{
      status: status,
      at: System.system_time(:microsecond),
      mobile: mobile,
      custom: custom,
      version: version,
      node: node()
    }

    case Phoenix.Tracker.update(@tracker, session, @topic, key(user_id), meta) do
      {:ok, _ref} ->
        :ok

      {:error, :nopresence} ->
        {:ok, _ref} = Phoenix.Tracker.track(@tracker, session, @topic, key(user_id), meta)
    end

    {:reply, :ok, recompute(state, user_id)}
  end

  # Новейший статус-текст — в отметки сессий человека на этом узле: каждая его сессия в кластере
  # получила ту же правку настроек и скажет её своему узлу.
  def handle_call({:custom_status, user_id, custom}, _from, state) do
    for {session, meta} <- sessions(user_id), node(session) == node() do
      case newest(custom, {meta.custom, meta.version}) do
        ^custom ->
          meta =
            meta
            |> Map.drop([:phx_ref, :phx_ref_prev])
            |> Map.merge(%{custom: elem(custom, 0), version: elem(custom, 1)})

          Phoenix.Tracker.update(@tracker, session, @topic, key(user_id), meta)

        _older ->
          :ok
      end
    end

    {:reply, :ok, recompute(state, user_id)}
  end

  def handle_call({:disconnect, user_id, session}, _from, state) do
    Phoenix.Tracker.untrack(@tracker, session, @topic, key(user_id))
    {:reply, :ok, recompute(state, user_id)}
  end

  # Отметки изменились — здесь или на другом узле (`Kitsulan.Presence.Tracker`), в том числе ушли
  # сессии упавшего узла.
  @impl true
  def handle_info({:diff, user_ids}, state),
    do: {:noreply, Enum.reduce(user_ids, state, &recompute(&2, &1))}

  # Пауза кончилась: сессий так и нет — теперь «не в сети».
  def handle_info({:offline_grace, user_id}, state),
    do: {:noreply, recompute(Map.delete(state, user_id), user_id, true)}

  def handle_info(_message, state), do: {:noreply, state}

  # --- Внутреннее ---

  defp key(user_id), do: Integer.to_string(user_id)

  defp sessions(user_id), do: Phoenix.Tracker.get_by_key(@tracker, @topic, key(user_id))

  defp known_custom(user_id, session) do
    case List.keyfind(sessions(user_id), session, 0) do
      {_, meta} -> {meta.custom, meta.version}
      nil -> {nil, 0}
    end
  end

  # Новейший по версии настроек: сессия могла прочесть их до чужой правки.
  defp newest({_, version} = custom, {_, known}) when version >= known, do: custom
  defp newest(_custom, known), do: known

  # Итог — последний выставленный статус среди подключённых сессий; с телефона —
  # если все они с телефона; статус-текст — новейший по версии настроек. Изменилось что угодно —
  # в ETS этого узла; рассылка сообществам — с узла-владельца человека. Сессий не осталось — сначала
  # пауза (`final` — она уже прошла).
  defp recompute(state, user_id, final \\ false) do
    sessions = sessions(user_id)

    presence =
      case sessions do
        [] ->
          @offline

        sessions ->
          metas = Enum.map(sessions, &elem(&1, 1))
          %{status: status} = Enum.max_by(metas, & &1.at)
          mobile = Enum.all?(metas, & &1.mobile)
          %{custom: custom} = Enum.max_by(metas, & &1.version)
          if status == :offline, do: @offline, else: {status, mobile, custom}
      end

    grace = Application.get_env(:kitsulan, :presence_offline_grace_ms, @offline_grace_ms)

    cond do
      presence == current(user_id) ->
        state

      sessions == [] and not final and grace > 0 ->
        if Map.has_key?(state, user_id),
          do: state,
          else:
            Map.put(state, user_id, Process.send_after(self(), {:offline_grace, user_id}, grace))

      true ->
        case presence do
          @offline -> :ets.delete(@table, user_id)
          {status, mobile, custom} -> :ets.insert(@table, {user_id, status, mobile, custom})
        end

        # Друг читает ETS своего узла. Межузловой сигнал мог обогнать
        # Phoenix.Tracker и оставить в интерфейсе старое состояние.
        Phoenix.PubSub.local_broadcast(
          Kitsulan.PubSub,
          friend_topic(user_id),
          {:friend_presence, user_id}
        )

        if Cluster.owner?({:user, user_id}), do: announce(user_id, presence)
        state
    end
  end

  def friend_topic(user_id), do: "presence:friend:#{user_id}"

  defp announce(user_id, presence) do
    for guild_id <- Guilds.member_guild_ids(user_id),
        do: Guilds.Server.presence(guild_id, user_id, presence)

    :ok
  end
end

defmodule Kitsulan.Presence.Tracker do
  @moduledoc """
  Отметки сессий для присутствия (Р342, `Kitsulan.Presence`): Phoenix.Tracker копирует их между узлами
  кластера ядра и снимает отметки упавшего узла. Об изменениях — процессу присутствия этого узла.
  """
  use Phoenix.Tracker

  def start_link(opts) do
    opts =
      Keyword.merge(
        [name: __MODULE__, pubsub_server: Kitsulan.PubSub, broadcast_period: 200],
        opts
      )

    Phoenix.Tracker.start_link(__MODULE__, opts, opts)
  end

  @impl true
  def init(_opts), do: {:ok, nil}

  @impl true
  def handle_diff(diff, state) do
    user_ids =
      for {_topic, {joins, leaves}} <- diff,
          {key, _meta} <- joins ++ leaves,
          uniq: true,
          do: String.to_integer(key)

    if user_ids != [], do: send(Kitsulan.Presence, {:diff, user_ids})
    {:ok, state}
  end
end
