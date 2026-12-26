defmodule Kitsulan.Threads.Commands do
  @moduledoc """
  Команды веток (Р360) — их выполняет процесс сообщества (`Kitsulan.Command`), как команды сообщений: права
  из памяти, участники активных веток — в `State.threads`.

  События — для `Kitsulan.Guilds.Fanout`:

  * `{:thread_created, ветка}` — новая ветка: участникам и подписанным сессиям, пост — всем, кому виден;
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
  alias Kitsulan.Threads.{ForumTag, Member, Thread}

  # Как у Fluxer (`ThreadConstants`).
  @max_active 1000
  @max_members 1000
  @durations [60, 1440, 4320, 10080]
  @default_duration 4320
  @max_name 100
  # Медленный режим — до 6 часов, как у канала.
  @max_slowmode_ms 21_600_000
  # Упоминание ролей добавляет в ветку не больше стольких людей на сообщение (как у Fluxer).
  @max_role_adds 250
  # Поиск сообщений — по стольким последним видимым веткам (`THREAD_SCOPE_MAX` Fluxer).
  @max_search_threads 5000
  @max_search_page 25
  @max_search_offset 9975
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
         {:ok, tags} <- creation_rules(state, actor, parent, kind, message_id, attrs),
         {:ok, name} <- check_name(attrs.name),
         {:ok, minutes} <- check_duration(Map.get(attrs, :auto_archive_minutes, 0), parent),
         {:ok, slowmode_ms} <- check_slowmode(Map.get(attrs, :slowmode_ms), parent),
         :ok <- below_active_limit(state),
         {:ok, source} <- source(parent_id, message_id),
         :ok <- creation_slowmode(state, actor, parent) do
      now = DateTime.utc_now()
      id = if message_id == 0, do: Snowflake.next_id(), else: message_id
      notice? = is_nil(parent.forum) and notice?(kind, parent_id, message_id)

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
        applied_tags: tags,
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

      case attrs[:starter] do
        nil ->
          events =
            [{:thread_created, thread}] ++
              source_events(state, touched) ++ notice_events(state, actor, parent_id, notice)

          {:ok, Threads.view(thread, actor), state, events}

        starter ->
          publish(state, actor, id, starter)
      end
    end
  end

  # Команда :create выполняется в транзакции Guilds.Server вместе с журналом.
  # Ошибка отправки откатывает и поток, и участника. События уходят после фиксации.
  defp publish(state, actor, id, starter) do
    with {:ok, sent, state, events} <- MessageCommands.forum_starter(state, actor, id, starter) do
      thread = Threads.with_counts!(state.threads[id])
      state = put_in(state.threads[id], thread)
      result = Map.put(sent, :view, Threads.view(thread, actor))
      ReadStates.mark_read!(state.guild.id, actor, thread.parent_id, id)
      read = {:read_states_changed, thread.parent_id, %{actor => ReadStates.read_up_to(id)}}
      {:ok, result, state, [{:thread_created, thread} | events] ++ [read]}
    end
  end

  defp creation_rules(state, actor, %{forum: nil} = parent, kind, message_id, attrs) do
    if attrs[:starter] do
      {:error, Error.invalid("channel_id", "нужен форум или медиаканал")}
    else
      with :ok <- may_create(state, actor, parent.id, kind, message_id), do: {:ok, []}
    end
  end

  defp creation_rules(state, actor, parent, :public, 0, %{starter: starter, applied_tags: tags}) do
    required = [:view_channel, :send_messages]
    needed = if starter.attachments == [], do: required, else: [:attach_files | required]
    moderator = Permissions.has?(Permissions.in_channel(state, actor, parent.id), :manage_threads)

    with :ok <- MessageCommands.require_channel(state, actor, parent.id, needed),
         :ok <- check_media(parent.kind, starter.attachments) do
      ForumTag.resolve(parent.forum.tags, [], tags, parent.forum.require_tag, moderator)
    end
  end

  defp creation_rules(_, _, _, _, _, _),
    do: {:error, Error.invalid("channel_id", "нужен публичный пост с первым сообщением")}

  defp check_media(:media, attachments) do
    if Enum.any?(
         attachments,
         &String.starts_with?(&1["mime"] || "", ["image/", "video/", "audio/"])
       ),
       do: :ok,
       else: {:error, Error.invalid("attachments", "прикрепите изображение, видео или аудио")}
  end

  defp check_media(_, _), do: :ok

  # Вложенных веток нет.
  defp thread_parent(state, parent_id) do
    cond do
      Map.has_key?(state.threads, parent_id) ->
        {:error, Error.invalid("channel_id", "в ветке ветку не создать")}

      true ->
        case Map.get(state.channels, parent_id) do
          nil ->
            {:error, Error.new(:not_found, "канал не найден")}

          %{kind: kind} = parent when kind in [:text, :news, :forum, :media] ->
            {:ok, parent}

          _ ->
            {:error, Error.invalid("channel_id", "этот канал не поддерживает ветки")}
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

  # Не задано — умолчание канала (Р360), у канала нет — 3 дня.
  defp check_duration(0, %{default_auto_archive_minutes: 0}), do: {:ok, @default_duration}
  defp check_duration(0, parent), do: {:ok, parent.default_auto_archive_minutes}
  defp check_duration(minutes, _parent), do: check_duration(minutes)

  defp check_duration(minutes) when minutes in @durations, do: {:ok, minutes}

  defp check_duration(_minutes),
    do: {:error, Error.invalid("auto_archive_minutes", "60, 1440, 4320 или 10080")}

  defp check_slowmode(nil, parent), do: {:ok, parent.default_thread_slowmode_ms}
  defp check_slowmode(ms, _parent), do: check_slowmode(ms)

  defp check_slowmode(ms) when ms in 0..@max_slowmode_ms, do: {:ok, ms}
  defp check_slowmode(_ms), do: {:error, Error.invalid("slowmode_ms", "до 6 часов")}

  defp below_active_limit(state) do
    if Enum.count(state.threads, fn {_id, thread} -> not thread.archived end) < @max_active,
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

  # --- Архивные ветки (шаг 2) ---

  @doc """
  Команда над каналом или веткой `channel_id` (`Kitsulan.Messages`): архивная ветка в памяти не живёт —
  на время команды она подгружается из базы, после — уходит, если осталась в архиве (сообщение её
  достаёт, `wake/3`).
  """
  def at(%State{} = state, channel_id, command) do
    if Map.has_key?(state.channels, channel_id) or Map.has_key?(state.threads, channel_id) do
      Kitsulan.Command.apply(command, state)
    else
      case Threads.load(state.guild.id, channel_id) do
        nil ->
          Kitsulan.Command.apply(command, state)

        thread ->
          case Kitsulan.Command.apply(command, put_in(state.threads[thread.id], thread)) do
            {:ok, reply, new_state, events} -> {:ok, reply, evict(new_state, thread.id), events}
            other -> other
          end
      end
    end
  end

  defp evict(state, thread_id) do
    case Map.fetch(state.threads, thread_id) do
      {:ok, %Thread{archived: true}} -> %{state | threads: Map.delete(state.threads, thread_id)}
      _ -> state
    end
  end

  @doc """
  Перед отправкой в ветку: заблокированная — только модератору; архивная — сообщение достаёт её из
  архива (как у Fluxer), если активных веток меньше предела. Не ветка — как есть.
  """
  @spec wake(State.t(), non_neg_integer(), non_neg_integer()) ::
          {:ok, State.t(), [term()]} | {:error, Error.t()}
  def wake(%State{} = state, actor, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} ->
        with :ok <- not_locked(state, actor, thread) do
          if thread.archived do
            with :ok <- below_active_limit(state) do
              {state, thread} = set!(state, thread, archived: false)
              {:ok, state, [{:thread_updated, thread}]}
            end
          else
            {:ok, state, []}
          end
        end

      :error ->
        {:ok, state, []}
    end
  end

  @doc "Реакции, закрепы и правка в ветке: в архивной — нельзя, в заблокированной — модератору."
  @spec writable(State.t(), non_neg_integer(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def writable(%State{} = state, actor, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} -> with :ok <- active(thread), do: not_locked(state, actor, thread)
      :error -> :ok
    end
  end

  @doc """
  Изменить ветку (`UpdateThreadRequest`): `changes` — `name`, `archived`, `locked`,
  `auto_archive_minutes`, `slowmode_ms`, `invitable`; nil — не менять. Правила — как у Fluxer.
  """
  def update(%State{} = state, actor, thread_id, changes) do
    changes = for {key, value} <- changes, value != nil, into: %{}, do: {key, value}

    with {:ok, thread} <- visible(state, actor, thread_id),
         {:ok, changes} <- post_changes(state, actor, thread, changes),
         {:ok, changes} <- check_changes(thread, changes),
         :ok <- may_patch(state, actor, thread, changes),
         :ok <- may_wake(state, thread, changes) do
      now = DateTime.utc_now()

      fields =
        changes
        |> Map.to_list()
        |> then(fn fields ->
          # Ушла в архив или вернулась, сменился срок — отсчёт заново (как у Fluxer).
          if Map.has_key?(changes, :archived) or Map.has_key?(changes, :auto_archive_minutes),
            do: [{:archived_at, now} | fields],
            else: fields
        end)

      {state, unpinned} = replace_pin(state, thread, changes)
      {state, thread} = set!(state, thread, fields)

      notice =
        if Map.has_key?(changes, :name),
          do:
            Store.add_thread_notice!(thread.id, state.guild.id, actor, :thread_renamed, %{
              "thread_id" => thread.id,
              "name" => thread.name,
              "user_id" => 0
            })

      {:ok, Threads.view(thread, actor), state,
       unpinned ++ [{:thread_updated, thread}] ++ notice_events(state, actor, thread.id, notice)}
    end
  end

  defp post_changes(state, actor, thread, changes) do
    forum = state.channels[thread.parent_id].forum
    moderator = moderator?(state, actor, thread)

    cond do
      is_nil(forum) and (Map.has_key?(changes, :applied_tags) or Map.has_key?(changes, :pinned)) ->
        {:error, Error.invalid("thread_id", "нужен пост форума или медиаканала")}

      Map.has_key?(changes, :pinned) and not moderator ->
        {:error, Error.new(:permission_denied, "закрепление — модератору веток")}

      changes[:pinned] == true and Map.get(changes, :archived, thread.archived) ->
        {:error, Error.invalid("pinned", "сначала верните пост из архива")}

      Map.has_key?(changes, :applied_tags) and not moderator and thread.owner_id != actor ->
        {:error, Error.new(:permission_denied, "теги меняет автор или модератор веток")}

      Map.has_key?(changes, :applied_tags) ->
        with {:ok, tags} <-
               ForumTag.resolve(
                 forum.tags,
                 thread.applied_tags,
                 changes.applied_tags,
                 forum.require_tag,
                 moderator
               ),
             do: {:ok, %{changes | applied_tags: tags}}

      true ->
        {:ok, changes}
    end
  end

  defp replace_pin(state, thread, %{pinned: true}) do
    case Enum.find_value(state.threads, fn {_, t} ->
           t.parent_id == thread.parent_id and t.pinned and t
         end) do
      nil ->
        {state, []}

      old ->
        {state, old} = set!(state, old, pinned: false)
        {state, [{:thread_updated, old}]}
    end
  end

  defp replace_pin(state, _, _), do: {state, []}

  # Значения: имя — как при создании, срок — из сроков Fluxer, `invitable` — только у приватной; что не
  # меняется — не изменение.
  defp check_changes(thread, changes) do
    Enum.reduce_while(changes, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      checked =
        case key do
          :name ->
            check_name(value)

          :auto_archive_minutes ->
            check_duration(value)

          :slowmode_ms ->
            check_slowmode(value)

          :invitable when thread.kind != :private ->
            {:error, Error.invalid("invitable", "только у приватной")}

          _ ->
            {:ok, value}
        end

      case checked do
        {:ok, value} ->
          if Map.fetch!(thread, key) == value,
            do: {:cont, {:ok, acc}},
            else: {:cont, {:ok, Map.put(acc, key, value)}}

        error ->
          {:halt, error}
      end
    end)
  end

  # `threadPatchRequirement` Fluxer.
  defp may_patch(state, actor, thread, changes) do
    moderator = moderator?(state, actor, thread)
    owner = thread.owner_id == actor
    waking = changes[:archived] == false and thread.archived
    stays_archived = thread.archived and changes[:archived] != false
    others = Map.drop(changes, [:archived]) != %{}
    locking = Map.has_key?(changes, :locked)

    cond do
      waking and not moderator and thread.locked ->
        {:error, Error.new(:failed_precondition, "ветка заблокирована", reason: :thread_locked)}

      waking and not moderator and not (owner or Thread.member?(thread, actor)) ->
        {:error, Error.new(:permission_denied, "достать из архива может участник или модератор")}

      stays_archived and others ->
        {:error, Error.new(:failed_precondition, "ветка в архиве", reason: :thread_archived)}

      locking and not moderator and not (changes.locked and owner) ->
        {:error, Error.new(:permission_denied, "снять блокировку может модератор веток")}

      thread.locked and not moderator ->
        {:error, Error.new(:failed_precondition, "ветка заблокирована", reason: :thread_locked)}

      (Map.has_key?(changes, :name) or Map.has_key?(changes, :auto_archive_minutes) or
         Map.has_key?(changes, :invitable) or changes[:archived] == true) and
          not (moderator or owner) ->
        {:error, Error.new(:permission_denied, "менять ветку могут её создатель и модератор")}

      Map.has_key?(changes, :slowmode_ms) and not moderator ->
        {:error, Error.new(:permission_denied, "медленный режим ветки — модератору")}

      true ->
        :ok
    end
  end

  defp may_wake(state, %Thread{archived: true}, %{archived: false}), do: below_active_limit(state)
  defp may_wake(_state, _thread, _changes), do: :ok

  # Запись ветки и память процесса: активная — в `state.threads`, архивная — вне её.
  defp set!(state, thread, fields) do
    fields = if fields[:archived], do: Keyword.put(fields, :pinned, false), else: fields
    stored = thread |> Ecto.Changeset.change(fields) |> Repo.update!()
    thread = Threads.with_counts!(%{stored | members: thread.members})

    threads =
      if thread.archived,
        do: Map.delete(state.threads, thread.id),
        else: Map.put(state.threads, thread.id, thread)

    {%{state | threads: threads}, thread}
  end

  @doc """
  Удалить ветку — модератору: строка — мягко (сообщения и файлы стирает уборка), исходное сообщение
  теряет сводку ветки.
  """
  def delete(%State{} = state, actor, thread_id) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <-
           if(moderator?(state, actor, thread),
             do: :ok,
             else: {:error, Error.new(:permission_denied, "удалить ветку — право manage_threads")}
           ),
         do: remove(state, thread)
  end

  @doc "Удалить ветку из панели администратора инстанса (`Kitsulan.Admin`): права сообщества не нужны."
  def admin_delete(%State{} = state, thread_id) do
    with {:ok, thread} <- fetch(state, thread_id), do: remove(state, thread)
  end

  defp remove(state, thread) do
    {:ok, touched} =
      Repo.transaction(fn ->
        Repo.update_all(from(t in Thread, where: t.id == ^thread.id),
          set: [deleted_at: DateTime.utc_now()]
        )

        if thread.from_message do
          case Store.fetch(thread.parent_id, thread.id) do
            {:ok, _message} -> Store.touch!(thread.parent_id, thread.id)
            _ -> nil
          end
        end
      end)

    state = %{state | threads: Map.delete(state.threads, thread.id)}
    {:ok, :ok, state, [{:thread_removed, thread} | source_events(state, touched)]}
  end

  @doc """
  Архивные ветки канала — новые в архиве первыми (`ListArchivedThreadsRequest`): `scope` — `:public`,
  `:private` (модератору) или `:joined_private`. Ответ — ветки глазами `actor` и есть ли ещё.
  """
  def list_archived(%State{} = state, actor, parent_id, scope, before_ms, before_id, limit) do
    limit = if limit in 2..100, do: limit, else: 50

    with {:ok, parent} <- thread_parent(state, parent_id),
         {:ok, floor} <- Kitsulan.Messages.History.in_channel(state, actor, parent.id),
         :ok <-
           if(
             scope != :private or
               Permissions.has?(Permissions.in_channel(state, actor, parent.id), :manage_threads),
             do: :ok,
             else: {:error, Error.new(:permission_denied, "все приватные — модератору веток")}
           ) do
      base =
        from t in Thread,
          where:
            t.parent_id == ^parent.id and t.id >= ^floor and t.archived and is_nil(t.deleted_at),
          limit: ^(limit + 1)

      query =
        case scope do
          :public ->
            from t in base, where: t.kind != :private, order_by: [desc: t.archived_at, desc: t.id]

          :private ->
            from t in base, where: t.kind == :private, order_by: [desc: t.archived_at, desc: t.id]

          :joined_private ->
            from t in base,
              join: m in Member,
              on: m.thread_id == t.id and m.user_id == ^actor,
              where: t.kind == :private,
              order_by: [desc: t.id]
        end

      query =
        cond do
          scope == :joined_private and before_id > 0 ->
            from t in query, where: t.id < ^before_id

          scope != :joined_private and before_ms > 0 ->
            from t in query, where: t.archived_at < ^DateTime.from_unix!(before_ms, :millisecond)

          true ->
            query
        end

      rows = Repo.all(query)
      {page, more} = Enum.split(rows, limit)

      views =
        page
        |> Threads.with_members()
        |> Threads.with_counts()
        |> Enum.map(&Threads.view(&1, actor))

      {:ok, %{threads: views, has_more: more != []}, state, []}
    end
  end

  @doc """
  Автоархив (`Kitsulan.Threads.Archiver`): активная ветка без сообщений дольше своего срока уходит в
  архив. Ответ — `:archived`, `:not_due` или `:gone`.
  """
  def auto_archive(%State{} = state, thread_id) do
    case Map.fetch(state.threads, thread_id) do
      {:ok, %Thread{archived: false} = thread} ->
        if due?(Threads.with_counts!(thread)) do
          {state, thread} = set!(state, thread, archived: true, archived_at: DateTime.utc_now())
          {:ok, :archived, state, [{:thread_updated, thread}]}
        else
          {:ok, :not_due, state, []}
        end

      _ ->
        {:ok, :gone, state, []}
    end
  end

  @doc "Пора ли ветке в архив: от последнего сообщения или последнего ухода в архив прошёл её срок."
  @spec due?(Thread.t(), DateTime.t()) :: boolean()
  def due?(%Thread{} = thread, now \\ DateTime.utc_now()) do
    last_message =
      if thread.last_message_id > 0,
        do: Snowflake.parse(thread.last_message_id).unix_ms,
        else: 0

    since = max(DateTime.to_unix(thread.archived_at, :millisecond), last_message)
    DateTime.to_unix(now, :millisecond) - since >= thread.auto_archive_minutes * 60_000
  end

  @doc """
  Канал стал новостным или текстовым (`Kitsulan.Guilds.Commands.update_channel/4`): публичные ветки в
  памяти — нового вида (база — `Kitsulan.Threads.retype!/2`), события — их изменение.
  """
  @spec retyped(State.t(), non_neg_integer(), atom() | nil) :: {State.t(), [term()]}
  def retyped(state, channel_id, kind) when kind in [:text, :news] do
    {from, to} = if kind == :news, do: {:public, :announcement}, else: {:announcement, :public}

    changed =
      for {_id, %Thread{parent_id: ^channel_id, kind: ^from} = thread} <- state.threads,
          do: %{thread | kind: to}

    threads = Enum.reduce(changed, state.threads, &Map.put(&2, &1.id, &1))

    {%{state | threads: threads},
     for(thread <- Threads.with_counts(changed), do: {:thread_updated, thread})}
  end

  def retyped(state, _channel_id, _kind), do: {state, []}

  # --- Уведомления, упоминания, поиск (шаг 3) ---

  @doc """
  Свои уведомления ветки (`UpdateThreadMemberSettingsRequest`): `changes` — `notify`, `muted`,
  `muted_until` (nil — не менять). Только участнику.
  """
  def update_member_settings(%State{} = state, actor, thread_id, changes) do
    with {:ok, thread} <- visible(state, actor, thread_id),
         :ok <- require_member(thread, actor) do
      fields = for {key, value} <- changes, value != nil, do: {key, value}

      fields =
        Enum.map(fields, fn
          {:muted_until, 0} -> {:muted_until, nil}
          field -> field
        end)

      member = thread.members[actor] |> Ecto.Changeset.change(fields) |> Repo.update!()

      state =
        if Map.has_key?(state.threads, thread.id),
          do: put_in(state.threads[thread.id].members[actor], member),
          else: state

      {:ok, member, state, [{:thread_member_updated, thread, actor, member}]}
    end
  end

  @doc """
  Сообщение в ветке упомянуло людей (`Kitsulan.Messages.Commands`): прямо упомянутые, кто видит канал, —
  участники (в приватную без `invitable` — только у модератора); люди упомянутых ролей — в публичной ветке,
  до #{@max_role_adds} на сообщение. Ответ — состояние, события и «добавлены не все».
  """
  @spec mentioned(State.t(), non_neg_integer(), non_neg_integer(), map()) ::
          {State.t(), [term()], boolean()}
  def mentioned(%State{} = state, actor, channel_id, mentions) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} -> mention_joins(state, actor, thread, mentions)
      :error -> {state, [], false}
    end
  end

  defp mention_joins(state, actor, thread, mentions) do
    joinable = fn user_id ->
      user_id != actor and not Thread.member?(thread, user_id) and
        sees_parent(state, user_id, thread) == :ok
    end

    direct =
      if thread.kind == :private and not thread.invitable and not moderator?(state, actor, thread),
        do: [],
        else: Enum.filter(mentions.user_ids, joinable)

    roles = MapSet.new(mentions.role_ids)

    by_role =
      if thread.kind == :private or MapSet.size(roles) == 0,
        do: [],
        else:
          for(
            {user_id, member} <- state.members,
            user_id not in direct,
            Enum.any?(member.role_ids, &MapSet.member?(roles, &1)),
            joinable.(user_id),
            do: user_id
          )
          |> Enum.sort()

    {by_role, over_cap} = Enum.split(by_role, @max_role_adds)
    room = max(@max_members - map_size(thread.members), 0)
    {joins, no_room} = Enum.split(direct ++ by_role, room)
    capped = over_cap != [] or Enum.any?(no_room, &(&1 in by_role))

    if joins == [] do
      {state, [], capped}
    else
      {state, thread, added} =
        Enum.reduce(joins, {state, thread, []}, fn user_id, {state, thread, added} ->
          {state, thread, member} = insert_member!(state, thread, user_id, false)
          {state, thread, [member | added]}
        end)

      added = Enum.reverse(added)

      {state,
       for(member <- added, do: {:thread_joined, thread, member.user_id}) ++
         member_events(state, thread, added, []), capped}
    end
  end

  @doc "Счётчики карточек не требуют вступления в ветку, в том числе в архиве."
  def forum_unreads(state, actor, parent_id, cursors) do
    with {:ok, parent} <- thread_parent(state, parent_id),
         {:ok, floor} <- Kitsulan.Messages.History.in_channel(state, actor, parent_id) do
      cond do
        is_nil(parent.forum) ->
          {:error, Error.invalid("channel_id", "нужен форум или медиаканал")}

        length(cursors) > 40 or
            Enum.any?(cursors, fn {id, ack} ->
              not valid_id?(id) or (ack != 0 and not valid_id?(ack))
            end) ->
          {:error, Error.invalid("threads", "до 40 отметок постов")}

        true ->
          {:ok,
           ReadStates.forum_unreads(
             actor,
             parent_id,
             Map.new(Enum.filter(cursors, fn {id, _} -> id >= floor end))
           ), state, []}
      end
    end
  end

  defp valid_id?(id), do: id in 1..9_223_372_036_854_775_807

  @doc """
  Ветки канала по имени (`SearchThreadsRequest`): с чтением истории; приватные — свои, модератору — все.
  Все слова — части имени; сначала имена, начинающиеся с запроса, затем — со свежими сообщениями.
  """
  def search(%State{} = state, actor, parent_id, options) do
    %{name: name, archived: archived, limit: limit, offset: offset, tags: tags} = options
    limit = if limit in 1..@max_search_page, do: limit, else: @max_search_page

    with {:ok, parent} <- thread_parent(state, parent_id),
         {:ok, floor} <- Kitsulan.Messages.History.in_channel(state, actor, parent.id),
         :ok <-
           if(length(tags) <= 20 and Enum.all?(tags, &valid_id?/1),
             do: :ok,
             else: {:error, Error.invalid("tags", "до 20 тегов")}
           ),
         :ok <-
           if(offset <= @max_search_offset,
             do: :ok,
             else: {:error, Error.invalid("offset", "не больше #{@max_search_offset}")}
           ) do
      moderator =
        Permissions.has?(Permissions.in_channel(state, actor, parent.id), :manage_threads)

      text = name |> String.slice(0, 100) |> String.downcase() |> String.trim()
      words = String.split(text, ~r/\s+/u, trim: true)

      query =
        from t in Thread,
          left_join: s in Kitsulan.Messages.ChannelState,
          on: s.channel_id == t.id,
          where: t.parent_id == ^parent.id and t.id >= ^floor and is_nil(t.deleted_at)

      query =
        if archived == nil, do: query, else: from(t in query, where: t.archived == ^archived)

      query =
        if moderator,
          do: query,
          else:
            from(t in query,
              where:
                t.kind != :private or
                  exists(
                    from m in Member,
                      where: m.thread_id == parent_as(:thread).id and m.user_id == ^actor
                  )
            )

      query = from(t in query, as: :thread)

      query =
        Enum.reduce(words, query, fn word, query ->
          from t in query, where: ilike(t.name, ^"%#{like_escape(word)}%")
        end)

      query =
        case {tags, options[:match_all]} do
          {[], _} -> query
          {_, true} -> from t in query, where: fragment("? @> ?::bigint[]", t.applied_tags, ^tags)
          _ -> from t in query, where: fragment("? && ?::bigint[]", t.applied_tags, ^tags)
        end

      total = Repo.aggregate(query, :count)

      query =
        case options[:sort] do
          :creation ->
            from t in query, order_by: [desc: t.id]

          :activity ->
            query

          _ ->
            from t in query,
              order_by: [desc: fragment("lower(?) LIKE ?", t.name, ^"#{like_escape(text)}%")]
        end

      rows =
        Repo.all(
          from [t, s] in query,
            order_by: [desc: fragment("GREATEST(?, ?)", s.last_message_id, t.id), desc: t.id],
            limit: ^limit,
            offset: ^offset
        )

      views =
        rows
        |> Threads.with_members()
        |> Threads.with_counts()
        |> Enum.map(&Threads.view(&1, actor))

      {:ok, %{threads: views, has_more: offset + length(rows) < total, total: total}, state, []}
    end
  end

  defp like_escape(text), do: String.replace(text, ~r/[\\%_]/u, "\\\\\\0")

  @doc """
  Ветки, где человек ищет сообщения (`Kitsulan.Messages.Search`): активные и архивные ветки читаемых им
  каналов `channel_ids` — публичные, свои приватные, модератору — все; последние #{@max_search_threads}.
  """
  @spec searchable(State.t(), non_neg_integer(), [non_neg_integer()]) :: [non_neg_integer()]
  def searchable(state, actor, channel_ids),
    do: Enum.map(searchable_parents(state, actor, channel_ids), &elem(&1, 0))

  def searchable_parents(%State{} = state, actor, channel_ids) do
    moderated =
      for id <- channel_ids,
          Permissions.has?(Permissions.in_channel(state, actor, id), :manage_threads),
          do: id

    Repo.all(
      from t in Thread,
        left_join: m in Member,
        on: m.thread_id == t.id and m.user_id == ^actor,
        where: t.parent_id in ^channel_ids and is_nil(t.deleted_at),
        where: t.kind != :private or not is_nil(m.user_id) or t.parent_id in ^moderated,
        order_by: [desc: t.id],
        limit: @max_search_threads,
        select: {t.id, t.parent_id}
    )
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

  # Активная — из памяти, архивная — из базы (`Kitsulan.Threads.load/2`).
  defp fetch(state, thread_id) do
    case Map.fetch(state.threads, thread_id) do
      {:ok, thread} ->
        {:ok, thread}

      :error ->
        case Threads.load(state.guild.id, thread_id) do
          nil -> {:error, Error.new(:not_found, "ветка не найдена")}
          thread -> {:ok, thread}
        end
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
