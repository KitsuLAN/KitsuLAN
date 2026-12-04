defmodule Kitsulan.Threads.Commands do
  @moduledoc """
  Команды веток (Р360) — их выполняет процесс сообщества (`Kitsulan.Command`), как команды сообщений: права
  из памяти, участники активных веток — в `State.threads`.

  События — для `Kitsulan.Guilds.Fanout`:

  * `{:thread_created, ветка}` — новая ветка: участникам и подписанным на ветки сессиям, кому видна;
  * `{:thread_joined, ветка, пользователь}` — его добавили: ветка — его сессиям;
  * `{:thread_updated, ветка}` — изменилась;
  * `{:thread_gone, ветка, пользователь}` — больше не видна ему (вышел из приватной, убрали);
  * `{:thread_member_updated, ветка, пользователь, участие | nil}` — своё участие — его сессиям;
  * `{:thread_members_updated, ветка, добавленные, убранные}` — участники изменились; добавленные —
    `{участие, участник сообщества}`.
  """

  import Ecto.Query, only: [from: 2]

  alias Kitsulan.{Error, Repo, Snowflake, Threads}
  alias Kitsulan.Guilds.{Permissions, State}
  alias Kitsulan.Messages.{Message, ReadStates, Store, Stream}
  alias Kitsulan.Messages.Commands, as: MessageCommands
  alias Kitsulan.Threads.{Member, Thread}

  # Как у Fluxer (`ThreadConstants`).
  @max_active 1000
  @max_members 1000
  @durations [60, 1440, 4320, 10080]
  @default_duration 4320
  @max_name 100
  # Медленный режим — до 6 часов, как у канала.
  @max_slowmode_ms 21_600_000
  # Ветка из сообщения: «создана ветка» в канале — только если сообщение не среди стольких последних.
  @recent 5

  # --- Создание ---

  @doc """
  Создать ветку в канале `parent_id`: `attrs` — `message_id` (0 — без сообщения), `name`, `kind`
  (`:public`, `:private`), `auto_archive_minutes` (0 — по умолчанию), `slowmode_ms` (nil — 0),
  `invitable` (nil — да). Ответ — ветка глазами создателя (`Kitsulan.Threads.view/2`).
  """
  def create(%State{} = state, actor, parent_id, attrs) do
    message_id = Map.get(attrs, :message_id, 0)

    with {:ok, parent} <- thread_parent(state, parent_id),
         {:ok, kind} <- new_kind(parent, message_id, Map.get(attrs, :kind)),
         :ok <- may_create(state, actor, parent_id, kind, message_id),
         {:ok, name} <- check_name(attrs.name),
         {:ok, minutes} <- check_duration(Map.get(attrs, :auto_archive_minutes, 0)),
         {:ok, slowmode_ms} <- check_slowmode(Map.get(attrs, :slowmode_ms)),
         :ok <- below_active_limit(state),
         {:ok, source} <- source(parent_id, message_id),
         :ok <- creation_slowmode(state, actor, parent) do
      now = DateTime.utc_now()
      id = if message_id == 0, do: Snowflake.next_id(), else: message_id
      notice? = notice?(kind, parent_id, message_id)

      thread = %Thread{
        id: id,
        guild_id: state.guild.id,
        parent_id: parent_id,
        kind: kind,
        owner_id: actor,
        name: name,
        invitable: kind != :private or Map.get(attrs, :invitable) != false,
        auto_archive_minutes: minutes,
        archived_at: now,
        slowmode_ms: slowmode_ms,
        from_message: message_id != 0,
        inserted_at: now
      }

      joined = [{actor, true} | source_author(state, actor, parent_id, source)]

      {:ok, {members, touched, notice}} =
        Repo.transaction(fn ->
          Stream.insert!(id, :thread)
          Repo.insert!(thread)

          members =
            for {user_id, interacted} <- joined do
              Repo.insert!(%Member{
                thread_id: id,
                user_id: user_id,
                guild_id: state.guild.id,
                joined_at: now,
                interacted: interacted
              })
            end

          # У исходного сообщения появилась ветка: клиенты догоняют его с её сводкой.
          touched = if source, do: Store.touch!(parent_id, message_id)

          notice =
            if notice?,
              do:
                Store.add_thread_notice!(parent_id, state.guild.id, actor, :thread_created, %{
                  "thread_id" => id,
                  "name" => name,
                  "user_id" => 0
                })

          {members, touched, notice}
        end)

      thread = %{thread | members: Map.new(members, &{&1.user_id, &1})}

      state =
        state |> put_in([Access.key!(:threads), id], thread) |> remember_created(actor, parent)

      events =
        [{:thread_created, thread}] ++
          source_events(state, touched) ++ notice_events(state, actor, parent_id, notice)

      {:ok, Threads.view(thread, actor), state, events}
    end
  end

  # Канал ветки — текстовый или новостной; у ветки веток нет.
  defp thread_parent(state, parent_id) do
    cond do
      Map.has_key?(state.threads, parent_id) ->
        {:error, Error.invalid("channel_id", "в ветке ветку не создать")}

      true ->
        case Map.get(state.channels, parent_id) do
          nil ->
            {:error, Error.new(:not_found, "канал не найден")}

          %{kind: kind} = parent when kind in [:text, :news] ->
            {:ok, parent}

          _ ->
            {:error, Error.invalid("channel_id", "ветки — только в текстовом и новостном канале")}
        end
    end
  end

  # В новостном — ветка новостей; из сообщения — публичная; без сообщения — какую просили.
  defp new_kind(%{kind: :news}, _message_id, :private),
    do: {:error, Error.invalid("kind", "в новостном канале приватных веток нет")}

  defp new_kind(%{kind: :news}, _message_id, _kind), do: {:ok, :announcement}
  defp new_kind(_parent, message_id, _kind) when message_id != 0, do: {:ok, :public}
  defp new_kind(_parent, _message_id, :private), do: {:ok, :private}

  defp new_kind(_parent, _message_id, kind) when kind in [nil, :public], do: {:ok, :public}

  defp new_kind(_parent, _message_id, _kind),
    do: {:error, Error.invalid("kind", "ветка новостей — только в новостном канале")}

  defp may_create(state, actor, parent_id, kind, message_id) do
    needed =
      cond do
        message_id != 0 -> [:view_channel, :create_public_threads, :read_history]
        kind == :private -> [:view_channel, :create_private_threads]
        true -> [:view_channel, :create_public_threads]
      end

    MessageCommands.require_channel(state, actor, parent_id, needed)
  end

  defp check_name(name) when is_binary(name) do
    name = String.trim(name)

    if String.length(name) in 1..@max_name,
      do: {:ok, name},
      else: {:error, Error.invalid("name", "от 1 до #{@max_name} символов")}
  end

  defp check_name(_name), do: {:error, Error.invalid("name", "нужно имя")}

  defp check_duration(0), do: {:ok, @default_duration}
  defp check_duration(minutes) when minutes in @durations, do: {:ok, minutes}

  defp check_duration(_minutes),
    do: {:error, Error.invalid("auto_archive_minutes", "60, 1440, 4320 или 10080")}

  defp check_slowmode(nil), do: {:ok, 0}
  defp check_slowmode(ms) when ms in 0..@max_slowmode_ms, do: {:ok, ms}
  defp check_slowmode(_ms), do: {:error, Error.invalid("slowmode_ms", "до 6 часов")}

  defp below_active_limit(state) do
    if map_size(state.threads) < @max_active,
      do: :ok,
      else:
        {:error,
         Error.new(:limit_exceeded, "в сообществе уже #{@max_active} активных веток",
           reason: :thread_limit,
           params: %{max: @max_active}
         )}
  end

  # Исходное сообщение: обычное (и ответ), без ветки.
  defp source(_parent_id, 0), do: {:ok, nil}

  defp source(parent_id, message_id) do
    with {:ok, message} <- Store.fetch(parent_id, message_id) do
      cond do
        message.kind != :default or message.forward != nil or message.crosspost != nil ->
          {:error, Error.invalid("message_id", "из этого сообщения ветку не создать")}

        Repo.exists?(from t in Thread, where: t.id == ^message_id) ->
          {:error,
           Error.new(:already_exists, "из этого сообщения ветка уже есть", reason: :thread_exists)}

        true ->
          {:ok, message}
      end
    end
  end

  # Автор исходного — участник, если он в сообществе и видит канал.
  defp source_author(_state, _actor, _parent_id, nil), do: []
  defp source_author(_state, actor, _parent_id, %{author_id: actor}), do: []
  defp source_author(_state, _actor, _parent_id, %{author_id: nil}), do: []

  defp source_author(state, _actor, parent_id, %{author_id: author}) do
    if Permissions.has?(Permissions.in_channel(state, author, parent_id), :view_channel),
      do: [{author, false}],
      else: []
  end

  # «Создана ветка» в канале: у приватной — нет; у ветки из сообщения — если оно не среди последних.
  defp notice?(:private, _parent_id, _message_id), do: false
  defp notice?(_kind, _parent_id, 0), do: true

  defp notice?(_kind, parent_id, message_id) do
    recent =
      Repo.all(
        from m in Message,
          where: m.channel_id == ^parent_id,
          order_by: [desc: m.id],
          limit: @recent,
          select: m.id
      )

    message_id not in recent
  end

  defp source_events(_state, nil), do: []

  defp source_events(state, {message, pts}) do
    message = Store.with_reactors(message)
    [{:message_updated, message, pts, MessageCommands.people(state, [message])}]
  end

  defp notice_events(_state, _actor, _channel_id, nil), do: []

  defp notice_events(state, actor, channel_id, %{message: message, pts: pts}) do
    [
      {:message_created, message, pts, MessageCommands.people(state, [message])},
      {:read_states_changed, channel_id, %{actor => ReadStates.read_up_to(message.id)}}
    ]
  end

  # Создание ветки — под медленным режимом канала (как у Fluxer), своим счётом.
  defp creation_slowmode(state, actor, parent) do
    interval = parent.slowmode_ms
    mask = Permissions.in_channel(state, actor, parent.id)
    exempt = Permissions.has?(mask, :manage_messages) or Permissions.has?(mask, :manage_channels)
    now = System.monotonic_time(:millisecond)

    case Map.fetch(state.last_sent, {actor, {:new_thread, parent.id}}) do
      {:ok, at} when interval > 0 and not exempt and now - at < interval ->
        {:error,
         Error.new(:rate_limited, "медленный режим канала",
           reason: :slowmode,
           retry_after_ms: interval - (now - at),
           rate_limit_scope: :channel,
           rate_limit_scope_id: parent.id
         )}

      _ ->
        :ok
    end
  end

  defp remember_created(state, actor, parent) do
    if parent.slowmode_ms > 0,
      do:
        put_in(
          state.last_sent[{actor, {:new_thread, parent.id}}],
          System.monotonic_time(:millisecond)
        ),
      else: state
  end

  # --- Чтение ---

  @doc "Ветка — тому, кто её видит; со свежими счётчиками."
  def get(%State{} = state, actor, thread_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         do: {:ok, Threads.view(Threads.with_counts!(thread), actor), state, []}
  end

  # --- Участники ---

  @doc "Вступить в ветку, которую видишь."
  def join(%State{} = state, actor, thread_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <- active(thread),
         :ok <- not_locked(state, actor, thread) do
      if Thread.member?(thread, actor) do
        {:ok, :ok, state, []}
      else
        with :ok <- below_member_limit(thread) do
          {state, thread, member} = insert_member!(state, thread, actor, false)
          {:ok, :ok, state, member_events(state, thread, [member], [])}
        end
      end
    end
  end

  @doc "Выйти из ветки."
  def leave(%State{} = state, actor, thread_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <- active(thread),
         :ok <- require_member(thread, actor) do
      {state, thread} = delete_member!(state, thread, actor)
      {:ok, :ok, state, removed_events(state, thread, actor)}
    end
  end

  @doc """
  Добавить в ветку участника сообщества, который видит её канал: нужно право писать в ветке; в приватную
  без `invitable` — модератору веток или модератора. В ветке — «добавлен участник».
  """
  def add_member(%State{} = state, actor, thread_id, actor), do: join(state, actor, thread_id)

  def add_member(%State{} = state, actor, thread_id, user_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <- active(thread),
         :ok <- not_locked(state, actor, thread),
         :ok <- MessageCommands.require_channel(state, actor, thread_id, [:send_messages]),
         :ok <- invitable(state, actor, user_id, thread),
         :ok <- sees_parent(state, user_id, thread) do
      if Thread.member?(thread, user_id) do
        {:ok, :ok, state, []}
      else
        with :ok <- below_member_limit(thread) do
          {state, thread, member} = insert_member!(state, thread, user_id, false)

          notice =
            Store.add_thread_notice!(thread.id, state.guild.id, actor, :thread_member_added, %{
              "thread_id" => thread.id,
              "name" => thread.name,
              "user_id" => user_id
            })

          {:ok, :ok, state,
           [{:thread_joined, thread, user_id} | member_events(state, thread, [member], [])] ++
             notice_events(state, actor, thread.id, notice)}
        end
      end
    end
  end

  @doc "Убрать участника: модератору веток, в приватной — и её создателю. В ветке — «убран участник»."
  def remove_member(%State{} = state, actor, thread_id, actor), do: leave(state, actor, thread_id)

  def remove_member(%State{} = state, actor, thread_id, user_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <- active(thread),
         :ok <- may_remove(state, actor, thread),
         :ok <- require_member(thread, user_id) do
      {state, thread} = delete_member!(state, thread, user_id)

      notice =
        Store.add_thread_notice!(thread.id, state.guild.id, actor, :thread_member_removed, %{
          "thread_id" => thread.id,
          "name" => thread.name,
          "user_id" => user_id
        })

      {:ok, :ok, state,
       removed_events(state, thread, user_id) ++ notice_events(state, actor, thread.id, notice)}
    end
  end

  @doc """
  После сообщения в ветке (`Kitsulan.Messages.Commands.send/4`): автор — участник, писавший. Не ветка или
  уже писал — ничего; ветка полна — автор не вступает.
  """
  @spec sent(State.t(), non_neg_integer(), non_neg_integer()) :: {State.t(), [term()]}
  def sent(%State{} = state, actor, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} ->
        case Map.fetch(thread.members, actor) do
          {:ok, %Member{interacted: true}} ->
            {state, []}

          {:ok, member} ->
            member = Repo.update!(Ecto.Changeset.change(member, interacted: true))
            state = put_in(state.threads[channel_id].members[actor], member)
            {state, [{:thread_member_updated, state.threads[channel_id], actor, member}]}

          :error ->
            if map_size(thread.members) < @max_members do
              {state, thread, member} = insert_member!(state, thread, actor, true)
              {state, member_events(state, thread, [member], [])}
            else
              {state, []}
            end
        end

      :error ->
        {state, []}
    end
  end

  @doc """
  После любой команды: ушедшие из сообщества — не участники активных веток, ветки удалённых каналов — не
  в памяти (строки уносят база и уборка; события, как у Fluxer, — удаление канала).
  """
  @spec prune(State.t(), State.t()) :: State.t()
  def prune(%State{} = old, %State{} = state) do
    gone = if map_size(old.members) > map_size(state.members), do: departed(old, state), else: []
    parentless? = old.channels !== state.channels

    if gone == [] and not parentless? do
      state
    else
      threads =
        for {id, thread} <- state.threads,
            Map.has_key?(state.channels, thread.parent_id),
            into: %{},
            do: {id, %{thread | members: Map.drop(thread.members, gone)}}

      %{state | threads: threads}
    end
  end

  defp departed(old, state),
    do: old.members |> Map.keys() |> Enum.reject(&Map.has_key?(state.members, &1))

  defp insert_member!(state, thread, user_id, interacted) do
    member =
      Repo.insert!(
        %Member{
          thread_id: thread.id,
          user_id: user_id,
          guild_id: state.guild.id,
          joined_at: DateTime.utc_now(),
          interacted: interacted
        },
        on_conflict: :replace_all,
        conflict_target: [:thread_id, :user_id]
      )

    thread = %{thread | members: Map.put(thread.members, user_id, member)}
    {put_in(state.threads[thread.id], thread), thread, member}
  end

  defp delete_member!(state, thread, user_id) do
    Repo.delete_all(from m in Member, where: m.thread_id == ^thread.id and m.user_id == ^user_id)

    thread = %{thread | members: Map.delete(thread.members, user_id)}
    {put_in(state.threads[thread.id], thread), thread}
  end

  # Добавленные — себе участие, всем — список; добавленные — с участием в сообществе и карточкой.
  defp member_events(state, thread, added, removed) do
    entries = Threads.entries(state, added)

    for(member <- added, do: {:thread_member_updated, thread, member.user_id, member}) ++
      [{:thread_members_updated, thread, entries, removed}]
  end

  defp removed_events(state, thread, user_id) do
    gone =
      if Permissions.has?(Permissions.in_thread(state, user_id, thread), :view_channel),
        do: [],
        else: [{:thread_gone, thread, user_id}]

    [{:thread_member_updated, thread, user_id, nil} | member_events(state, thread, [], [user_id])] ++
      gone
  end

  # --- Проверки ---

  # Ветка, которую человек видит: активная — из памяти.
  defp visible(state, actor, thread_id) do
    with {:ok, thread} <- fetch(state, thread_id) do
      if Permissions.has?(Permissions.in_thread(state, actor, thread), :view_channel),
        do: {:ok, thread},
        else: {:error, Error.new(:not_found, "ветка не найдена")}
    end
  end

  defp fetch(state, thread_id) do
    case Map.fetch(state.threads, thread_id) do
      {:ok, thread} -> {:ok, thread}
      :error -> {:error, Error.new(:not_found, "ветка не найдена")}
    end
  end

  defp active(%Thread{archived: false}), do: :ok

  defp active(%Thread{}),
    do: {:error, Error.new(:failed_precondition, "ветка в архиве", reason: :thread_archived)}

  defp not_locked(state, actor, %Thread{locked: true} = thread) do
    if moderator?(state, actor, thread),
      do: :ok,
      else:
        {:error, Error.new(:failed_precondition, "ветка заблокирована", reason: :thread_locked)}
  end

  defp not_locked(_state, _actor, _thread), do: :ok

  defp moderator?(state, user_id, thread),
    do:
      Permissions.has?(Permissions.in_channel(state, user_id, thread.parent_id), :manage_threads)

  defp require_member(thread, user_id) do
    if Thread.member?(thread, user_id),
      do: :ok,
      else: {:error, Error.new(:not_found, "не участник ветки")}
  end

  defp below_member_limit(thread) do
    if map_size(thread.members) < @max_members,
      do: :ok,
      else:
        {:error,
         Error.new(:limit_exceeded, "в ветке уже #{@max_members} участников",
           reason: :thread_member_limit,
           params: %{max: @max_members}
         )}
  end

  # Приватная без `invitable`: добавляет модератор или добавляют модератора.
  defp invitable(state, actor, user_id, %Thread{kind: :private, invitable: false} = thread) do
    if moderator?(state, actor, thread) or moderator?(state, user_id, thread),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "добавлять в эту ветку могут модераторы")}
  end

  defp invitable(_state, _actor, _user_id, _thread), do: :ok

  defp sees_parent(state, user_id, thread) do
    if Permissions.has?(Permissions.in_channel(state, user_id, thread.parent_id), :view_channel),
      do: :ok,
      else: {:error, Error.invalid("user_id", "человек не видит канал ветки")}
  end

  defp may_remove(state, actor, thread) do
    if moderator?(state, actor, thread) or (thread.kind == :private and thread.owner_id == actor),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "убирать участников — право manage_threads")}
  end
end
