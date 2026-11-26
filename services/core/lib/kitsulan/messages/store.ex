defmodule Kitsulan.Messages.Store do
  @moduledoc """
  Хранение сообщений канала — общее для гильдий и личных каналов: строка
  сообщения, `pts` и журнал изменений (Р19), версии правок (Р42, Р48),
  проверка текста, `nonce`, ответы и люди пачки (Р20).

  Права и рассылка — у писателя канала: процесса гильдии
  (`Kitsulan.Messages.Commands`) или процесса личного канала
  (`Kitsulan.Direct.Commands`). `insert!/1`, `update!/4` и `delete!/2`
  вызываются внутри его транзакции.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{Change, ChannelState, Message, Revision}

  @max_content 4_000
  @max_delete 100
  # Р48: дальше старые версии вытесняются.
  @max_revisions 100

  def max_delete, do: @max_delete

  # --- Проверки ---

  @spec check_content(String.t() | nil) :: {:ok, String.t()} | {:error, Error.t()}
  def check_content(content) do
    content = String.trim(content || "")

    cond do
      content == "" ->
        {:error, Error.invalid("content", "пустое сообщение")}

      String.length(content) > @max_content ->
        {:error, Error.new(:limit_exceeded, "сообщение длиннее #{@max_content} символов")}

      true ->
        {:ok, content}
    end
  end

  @doc "Сообщение автора с этим `nonce` — повтор из офлайн-очереди; 0 — не задан."
  def by_nonce(_author, 0), do: nil

  def by_nonce(author, nonce),
    do: Repo.one(from m in Message, where: m.author_id == ^author and m.nonce == ^nonce)

  def fetch(channel_id, message_id) do
    case Repo.get(Message, message_id) do
      %Message{channel_id: ^channel_id} = message -> {:ok, message}
      _ -> {:error, Error.new(:not_found, "сообщение не найдено")}
    end
  end

  @doc "Ответ только на сообщение того же канала; иначе — не ответ."
  def reply_to(_channel_id, 0), do: nil

  def reply_to(channel_id, id) do
    if Repo.exists?(from m in Message, where: m.id == ^id and m.channel_id == ^channel_id), do: id
  end

  @doc "Сообщения канала среди `ids` — для удаления."
  def found(channel_id, ids),
    do: Repo.all(from m in Message, where: m.channel_id == ^channel_id and m.id in ^ids)

  # --- Изменения ---

  @doc "Новое сообщение: `pts`, строка, запись в журнал. `fields` — поля `Message` с `id`."
  @spec insert!(map()) :: {Message.t(), pos_integer()}
  def insert!(%{id: id, channel_id: channel_id} = fields) do
    pts = bump_pts(channel_id, {:set, id})
    message = Repo.insert!(struct(Message, Map.put(fields, :created_pts, pts)))
    record_change(channel_id, pts, :upsert, [id])
    {message, pts}
  end

  @doc """
  Правка: прежний текст — в версии (если текст изменился), строка, `pts`,
  журнал. `changes` — прочие поля, например упоминания.
  """
  @spec update!(Message.t(), String.t(), integer(), keyword()) :: {Message.t(), pos_integer()}
  def update!(%Message{} = message, content, issued_at_ms, changes \\ []) do
    if content != message.content, do: keep_revision!(message)

    updated =
      message
      |> Ecto.Changeset.change(
        [content: content, edited_at: DateTime.utc_now(), edit_issued_at_ms: issued_at_ms] ++
          changes
      )
      |> Repo.update!()

    pts = bump_pts(message.channel_id, nil)
    record_change(message.channel_id, pts, :upsert, [updated.id])
    {updated, pts}
  end

  @doc "Удаление пачки: строки (версии — каскадом), последнее сообщение, `pts`, надгробие."
  @spec delete!(non_neg_integer(), [non_neg_integer()]) :: pos_integer()
  def delete!(channel_id, ids) do
    Repo.delete_all(from m in Message, where: m.id in ^ids)

    last =
      Repo.one(from m in Message, where: m.channel_id == ^channel_id, select: max(m.id)) || 0

    pts = bump_pts(channel_id, {:set, last})
    record_change(channel_id, pts, :delete, ids)
    pts
  end

  # --- Люди пачки (Р20) ---

  @doc "Сообщения, на которые отвечают сообщения пачки: id → сообщение."
  def replies(messages) do
    case messages |> Enum.map(& &1.reply_to_id) |> Enum.reject(&is_nil/1) do
      [] -> %{}
      ids -> Repo.all(from m in Message, where: m.id in ^ids) |> Map.new(&{&1.id, &1})
    end
  end

  @doc "Авторы, упомянутые и авторы ответов пачки."
  def user_ids(messages, replies) do
    (Enum.map(messages, & &1.author_id) ++
       Enum.flat_map(messages, & &1.mention_user_ids) ++
       Enum.map(Map.values(replies), & &1.author_id))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def users(user_ids), do: Repo.all(from u in User, where: u.id in ^user_ids)

  # --- Внутреннее ---

  # Прежний текст и когда он появился — создание или прошлая правка.
  defp keep_revision!(message) do
    Repo.insert!(%Revision{
      message_id: message.id,
      content: message.content,
      created_at: message.edited_at || message.inserted_at
    })

    # Сотая версия с конца — граница; всё старше уходит.
    boundary =
      Repo.one(
        from r in Revision,
          where: r.message_id == ^message.id,
          order_by: [desc: r.created_at],
          offset: ^(@max_revisions - 1),
          limit: 1,
          select: r.created_at
      )

    if boundary do
      Repo.delete_all(
        from r in Revision, where: r.message_id == ^message.id and r.created_at < ^boundary
      )
    end
  end

  # Следующий pts канала; `{:set, id}` заодно ставит последнее сообщение.
  defp bump_pts(channel_id, last) do
    {on_conflict, initial_last} =
      case last do
        {:set, id} ->
          {from(s in ChannelState, update: [inc: [pts: 1], set: [last_message_id: ^id]]), id}

        nil ->
          {from(s in ChannelState, update: [inc: [pts: 1]]), 0}
      end

    {1, [%{pts: pts}]} =
      Repo.insert_all(
        ChannelState,
        [%{channel_id: channel_id, pts: 1, last_message_id: initial_last}],
        on_conflict: on_conflict,
        conflict_target: :channel_id,
        returning: [:pts]
      )

    pts
  end

  defp record_change(channel_id, pts, op, ids) do
    Repo.insert!(%Change{channel_id: channel_id, pts: pts, op: op, message_ids: ids})
  end
end
