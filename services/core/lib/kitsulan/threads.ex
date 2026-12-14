defmodule Kitsulan.Threads do
  @moduledoc """
  Ветки (Р360, паритет с Fluxer 1.2) — свой поток сообщений внутри текстового или новостного канала
  (`Kitsulan.Threads.Thread`). Сообщения, история, прочитанное, реакции и файлы ветки — как у канала
  (`Kitsulan.Messages`, `channel_id` — id ветки): права ветки считает `Kitsulan.Guilds.Permissions.in_thread/3`.

  - **Писатель** — процесс сообщества (`Kitsulan.Threads.Commands`): он держит активные ветки с участниками
    (`State.threads`), архивные — в базе.
  - **Создание** (`create/3`) — из сообщения канала (публичная, id — id сообщения) или без него
    (публичная или приватная). Создатель и автор исходного — сразу участники.
  - **Участники** — `join/2`, `leave/2`, `add_member/3`, `remove_member/3`; пишущий в ветку — участник
    (`Kitsulan.Threads.Commands.sent/3`).
  - **Кому что** — `Kitsulan.Guilds.Fanout`: события ветки и её сообщений — участникам и сессиям,
    подписанным на ветки сообщества (`Kitsulan.Guilds.Server.subscribe_threads/4`), которым она видна.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Messages, Repo}
  alias Kitsulan.Guilds.Server
  alias Kitsulan.Messages.ChannelState
  alias Kitsulan.Threads.{Commands, Member, Thread}

  @typedoc """
  Ветка глазами одного человека — для ответа и событий: ветка без чужих участников, его участие (nil — не
  участник) и число участников.
  """
  @type view :: %{thread: Thread.t(), self: Member.t() | nil, member_count: non_neg_integer()}

  @doc "Создать ветку в канале `channel_id` (`attrs` — поля `CreateThreadRequest`). Ответ — ветка глазами создателя."
  @spec create(non_neg_integer(), non_neg_integer(), map()) ::
          {:ok, view() | %{view: view(), message: struct(), pts: integer(), replies: map()}}
          | {:error, Error.t()}
  def create(actor, channel_id, attrs) do
    with {:ok, guild_id} <- community(channel_id),
         do: Server.run(guild_id, {Commands, :create, [actor, channel_id, attrs]})
  end

  @doc "Ветка — тому, кто её видит."
  @spec get(non_neg_integer(), non_neg_integer()) :: {:ok, view()} | {:error, Error.t()}
  def get(actor, thread_id), do: run(thread_id, :get, [actor, thread_id])

  @doc "Вступить в ветку."
  def join(actor, thread_id), do: run(thread_id, :join, [actor, thread_id])

  @doc "Выйти из ветки."
  def leave(actor, thread_id), do: run(thread_id, :leave, [actor, thread_id])

  @doc "Добавить участника сообщества в ветку."
  def add_member(actor, thread_id, user_id),
    do: run(thread_id, :add_member, [actor, thread_id, user_id])

  @doc "Убрать участника из ветки."
  def remove_member(actor, thread_id, user_id),
    do: run(thread_id, :remove_member, [actor, thread_id, user_id])

  @doc "Изменить ветку (`Kitsulan.Threads.Commands.update/4`)."
  def update(actor, thread_id, changes), do: run(thread_id, :update, [actor, thread_id, changes])

  @doc "Удалить ветку — модератору."
  def delete(actor, thread_id), do: run(thread_id, :delete, [actor, thread_id])

  @doc "Удалить ветку из панели администратора инстанса — без прав сообщества."
  def admin_delete(thread_id), do: run(thread_id, :admin_delete, [thread_id])

  @doc "Свои уведомления ветки (`Kitsulan.Threads.Commands.update_member_settings/4`)."
  def update_member_settings(actor, thread_id, changes),
    do: run(thread_id, :update_member_settings, [actor, thread_id, changes])

  @doc "Ветки канала по имени (`Kitsulan.Threads.Commands.search/4`)."
  def search(actor, channel_id, options) do
    with {:ok, guild_id} <- community(channel_id),
         do:
           Server.run(
             guild_id,
             {Commands, :search, [actor, channel_id, options]}
           )
  end

  @doc """
  Архивные ветки канала (`Kitsulan.Threads.Commands.list_archived/7`): `scope` — `:public`, `:private`,
  `:joined_private`.
  """
  def list_archived(actor, channel_id, scope, before_ms, before_id, limit) do
    with {:ok, guild_id} <- community(channel_id),
         do:
           Server.run(
             guild_id,
             {Commands, :list_archived, [actor, channel_id, scope, before_ms, before_id, limit]}
           )
  end

  @doc "Число непрочитанных ответов на карточках одного форума."
  def forum_unreads(actor, channel_id, cursors) do
    with {:ok, guild_id} <- community(channel_id),
         do: Server.run(guild_id, {Commands, :forum_unreads, [actor, channel_id, cursors]})
  end

  defp run(thread_id, fun, args) do
    with {:ok, guild_id} <- community(thread_id),
         do: Server.run(guild_id, {Commands, fun, args})
  end

  # Сообщество ветки или канала; у личного каналов веток нет.
  defp community(channel_id) do
    case Messages.route(channel_id) do
      {:ok, 0} -> {:error, Error.new(:not_found, "канал не найден")}
      other -> other
    end
  end

  # --- Для процесса сообщества ---

  @doc "Активные ветки сообщества с участниками — при загрузке его процесса."
  @spec load_active(non_neg_integer()) :: %{non_neg_integer() => Thread.t()}
  def load_active(guild_id) do
    members =
      Repo.all(
        from m in Member,
          join: t in Thread,
          on: t.id == m.thread_id,
          where: t.guild_id == ^guild_id and not t.archived and is_nil(t.deleted_at)
      )
      |> Enum.group_by(& &1.thread_id)

    Repo.all(
      from t in Thread, where: t.guild_id == ^guild_id and not t.archived and is_nil(t.deleted_at)
    )
    |> Map.new(fn thread ->
      {thread.id,
       %{thread | members: Map.new(Map.get(members, thread.id, []), &{&1.user_id, &1})}}
    end)
  end

  @doc "Ветка сообщества с участниками — активная или архивная; удалённой и чужой — nil."
  @spec load(non_neg_integer(), non_neg_integer()) :: Thread.t() | nil
  def load(guild_id, thread_id) do
    case Repo.get(Thread, thread_id) do
      %Thread{guild_id: ^guild_id, deleted_at: nil} = thread -> hd(with_members([thread]))
      _ -> nil
    end
  end

  @doc "Ветки с участниками (`members`) — одним запросом."
  @spec with_members([Thread.t()]) :: [Thread.t()]
  def with_members([]), do: []

  def with_members(threads) do
    ids = Enum.map(threads, & &1.id)

    members =
      Repo.all(from m in Member, where: m.thread_id in ^ids) |> Enum.group_by(& &1.thread_id)

    for thread <- threads,
        do: %{thread | members: Map.new(Map.get(members, thread.id, []), &{&1.user_id, &1})}
  end

  @doc "Есть ли в канале приватные ветки (Р360): такой канал новостным не становится."
  @spec private_in?(non_neg_integer()) :: boolean()
  def private_in?(channel_id) do
    Repo.exists?(
      from t in Thread,
        where: t.parent_id == ^channel_id and t.kind == :private and is_nil(t.deleted_at)
    )
  end

  @doc """
  Канал стал новостным (`:news`) или текстовым (`:text`): его публичные ветки — ветки новостей и обратно
  (в транзакции вызывающего).
  """
  @spec retype!(non_neg_integer(), :news | :text) :: {non_neg_integer(), nil}
  def retype!(channel_id, kind) do
    {from, to} = if kind == :news, do: {:public, :announcement}, else: {:announcement, :public}

    Repo.update_all(from(t in Thread, where: t.parent_id == ^channel_id and t.kind == ^from),
      set: [kind: to]
    )
  end

  @doc "Ветка глазами `user_id` (`t:view/0`)."
  @spec view(Thread.t(), non_neg_integer()) :: view()
  def view(%Thread{} = thread, user_id) do
    %{
      thread: %{thread | members: %{}},
      self: Map.get(thread.members, user_id),
      member_count: map_size(thread.members)
    }
  end

  @doc """
  Участники ветки для списков (`ThreadMemberEntry`): `{участие, участник сообщества | nil, карточка |
  nil}`.
  """
  @spec entries(Kitsulan.Guilds.State.t(), [Member.t()]) :: [
          {Member.t(), struct() | nil, struct() | nil}
        ]
  def entries(state, members) do
    users =
      members
      |> Enum.map(& &1.user_id)
      |> Kitsulan.Messages.Store.users()
      |> Map.new(&{&1.id, &1})

    for m <- members, do: {m, state.members[m.user_id], users[m.user_id]}
  end

  @doc "Ветки из `threads`, которые видит `user_id`, — его глазами."
  @spec visible(Kitsulan.Guilds.State.t(), [Thread.t()], non_neg_integer()) :: [view()]
  def visible(state, threads, user_id) do
    for thread <- threads,
        Kitsulan.Guilds.Permissions.has?(
          Kitsulan.Guilds.Permissions.in_thread(state, user_id, thread),
          :view_channel
        ),
        do: view(thread, user_id)
  end

  @doc """
  Свежие счётчики сообщений веток (их ведёт триггер базы), последнее сообщение и `pts` — перед ответом
  и событием. Ответ — те же ветки по порядку.
  """
  @spec with_counts([Thread.t()]) :: [Thread.t()]
  def with_counts([]), do: []

  def with_counts(threads) do
    ids = Enum.map(threads, & &1.id)

    counts =
      Repo.all(
        from t in Thread,
          left_join: s in ChannelState,
          on: s.channel_id == t.id,
          where: t.id in ^ids,
          select:
            {t.id,
             {t.message_count, t.total_message_sent, coalesce(s.last_message_id, 0),
              coalesce(s.pts, 0)}}
      )
      |> Map.new()

    Enum.map(threads, fn thread ->
      {messages, total, last, pts} = Map.get(counts, thread.id, {0, 0, 0, 0})

      %{
        thread
        | message_count: messages,
          total_message_sent: total,
          last_message_id: last,
          pts: pts
      }
    end)
  end

  @doc "Одна ветка со свежими счётчиками (`with_counts/1`)."
  @spec with_counts!(Thread.t()) :: Thread.t()
  def with_counts!(%Thread{} = thread), do: hd(with_counts([thread]))
end
