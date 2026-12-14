defmodule Kitsulan.Guilds.Stickers do
  @moduledoc """
  Стикеры сообщества (Р292). Как свои эмодзи (`Kitsulan.Guilds.Emojis`): картинка в
  `kitsulan:instance` по паспорту `GUILD_STICKER`, право `manage_expressions`, картинка по id —
  `GET /stickers/{id}` ядра; общее — `Kitsulan.Guilds.Expressions`. До 500 в сообществе.

  В сообщении — до 3 стикеров из сообществ, где автор состоит (Р61): сообщение хранит, какими они
  были при отправке (`for_message/2`), картинку клиент берёт по id. Удалённый стикер отпускает
  картинку — в старых сообщениях она пропадает.
  """

  alias Kitsulan.{Error, Files, Repo, Snowflake}
  alias Kitsulan.Guilds.{Expressions, State, Sticker}

  @max_stickers 500
  @max_per_message 3
  @max_tags 10

  # --- До процесса сообщества ---

  @doc "Проверить новый стикер и сослаться на его картинку: готовый стикер с анимацией."
  @spec ref(map()) :: {:ok, map()} | {:error, Error.t()}
  def ref(attrs) do
    with {:ok, fields} <- check(attrs, true),
         {:ok, animated} <- Expressions.ref_image(attrs.blake3) do
      {:ok, Map.merge(fields, %{blake3: attrs.blake3, animated: animated})}
    end
  end

  # --- Команды структуры ---

  @doc "Добавить готовый стикер; не прошёл — его ссылка отпускается в той же транзакции."
  def create(%State{} = state, actor, {:clone, expression}) do
    # За время запроса к хранилищу разрешение могло измениться. Картинка у id неизменна.
    with {:ok, source} <- Expressions.clone_source(expression, state.guild.id) do
      item = %{source | name: Expressions.copy_name(source.name, state.stickers, 30)}
      create(state, actor, item)
    end
  end

  def create(%State{} = state, actor, ready) do
    result =
      with :ok <- Expressions.may_manage(state, actor) do
        if map_size(state.stickers) < @max_stickers,
          do: :ok,
          else:
            {:error,
             Error.new(:limit_exceeded, "предел стикеров в сообществе: #{@max_stickers}",
               reason: :sticker_limit,
               params: %{max: @max_stickers}
             )}
      end

    case result do
      :ok ->
        sticker =
          Repo.insert!(%Sticker{
            id: Snowflake.next_id(),
            guild_id: state.guild.id,
            name: ready.name,
            description: ready.description,
            tags: ready.tags,
            blake3: ready.blake3,
            animated: ready.animated,
            creator_id: actor
          })

        state = put_in(state.stickers[sticker.id], sticker)
        {:ok, sticker, state, [{:stickers_updated, list(state)}]}

      {:error, _} = error ->
        error
    end
  end

  @doc "Имя, описание, теги; незаданное не меняется."
  def update(%State{} = state, actor, sticker_id, attrs) do
    with :ok <- Expressions.may_manage(state, actor),
         {:ok, sticker} <- fetch(state, sticker_id),
         {:ok, changes} <- check(attrs, false) do
      changes = Enum.filter(changes, fn {field, value} -> Map.fetch!(sticker, field) != value end)

      if changes == [] do
        {:ok, sticker, state, []}
      else
        updated = sticker |> Ecto.Changeset.change(changes) |> Repo.update!()
        state = put_in(state.stickers[updated.id], updated)
        {:ok, updated, state, [{:stickers_updated, list(state)}]}
      end
    end
  end

  @doc "Удалить; картинка — в очередь снятия ссылок той же транзакцией."
  def delete(%State{} = state, actor, sticker_id) do
    with :ok <- Expressions.may_manage(state, actor),
         {:ok, sticker} <- fetch(state, sticker_id) do
      Repo.delete!(sticker)
      Files.release_profile_images!([sticker.blake3])
      state = %{state | stickers: Map.delete(state.stickers, sticker.id)}
      {:ok, :deleted, state, [{:stickers_updated, list(state)}]}
    end
  end

  @doc "Паспорт загрузки стикера — только с правом `manage_expressions`."
  def may_upload(%State{} = state, actor) do
    with :ok <- Expressions.may_manage(state, actor), do: {:ok, :ok, state, []}
  end

  @doc "Список для настроек — участнику сообщества."
  def list_for(%State{} = state, actor) do
    if Map.has_key?(state.members, actor),
      do: {:ok, list(state), state, []},
      else: {:error, Error.new(:not_found, "гильдия не найдена")}
  end

  @doc "Стикеры сообщества по порядку добавления."
  @spec list(State.t()) :: [Sticker.t()]
  def list(%State{stickers: stickers}), do: stickers |> Map.values() |> Enum.sort_by(& &1.id)

  # --- В сообщении (Р61) ---

  @doc """
  Стикеры сообщения: до #{@max_per_message}, каждый — из сообщества, где автор состоит; в порядке
  `ids`, какими они есть сейчас. Иначе — отказ у `sticker_ids`.
  """
  @spec for_message(non_neg_integer(), [non_neg_integer()]) ::
          {:ok, [map()]} | {:error, Error.t()}
  def for_message(_user_id, []), do: {:ok, []}

  def for_message(user_id, ids) do
    ids = Enum.uniq(ids)
    usable = Expressions.usable(Sticker, user_id, ids)

    cond do
      length(ids) > @max_per_message ->
        {:error, Error.invalid("sticker_ids", "не больше #{@max_per_message} стикеров")}

      Enum.any?(ids, &(not Map.has_key?(usable, &1))) ->
        {:error,
         Error.invalid("sticker_ids", "такого стикера нет или вы не состоите в его сообществе")}

      true ->
        {:ok,
         for id <- ids do
           sticker = usable[id]
           %{"id" => sticker.id, "name" => sticker.name, "animated" => sticker.animated}
         end}
    end
  end

  @doc "Картинка стикера по id для `GET /stickers/{id}`."
  @spec image(non_neg_integer()) :: binary() | nil
  def image(sticker_id), do: Expressions.image(Sticker, sticker_id)

  # --- Проверки ---

  defp fetch(state, sticker_id) do
    case state.stickers[sticker_id] do
      nil -> {:error, Error.new(:not_found, "стикер не найден")}
      sticker -> {:ok, sticker}
    end
  end

  # Поля стикера: при создании имя обязательно, при правке — только заданные.
  defp check(attrs, new?) do
    with {:ok, name} <- field(attrs, :name, new?, &check_name/1),
         {:ok, description} <- field(attrs, :description, new?, &check_description/1),
         {:ok, tags} <- field(attrs, :tags, new?, &check_tags/1) do
      {:ok,
       %{name: name, description: description, tags: tags}
       |> Map.reject(fn {_field, value} -> value == :keep end)}
    end
  end

  defp field(attrs, key, new?, check) do
    case Map.get(attrs, key) do
      nil when new? -> check.(if key == :tags, do: [], else: "")
      nil -> {:ok, :keep}
      value -> check.(value)
    end
  end

  defp check_name(name) do
    name = String.trim(name)

    if String.length(name) in 2..30,
      do: {:ok, name},
      else: {:error, Error.invalid("name", "имя стикера: 2–30 символов")}
  end

  defp check_description(description) do
    description = String.trim(description)

    if String.length(description) <= 500,
      do: {:ok, description},
      else: {:error, Error.invalid("description", "описание стикера — до 500 символов")}
  end

  defp check_tags(tags) do
    tags = tags |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    if length(tags) <= @max_tags and Enum.all?(tags, &(String.length(&1) <= 30)),
      do: {:ok, tags},
      else: {:error, Error.invalid("tags", "до #{@max_tags} тегов, каждый до 30 символов")}
  end
end
