defmodule Kitsulan.Guilds.Emojis do
  @moduledoc """
  Свои эмодзи сообщества (Р292). Картинка — BLAKE3 в `kitsulan:instance`; клиент берёт её по id
  (`GET /emojis/{id}` ядра — переадресация на файл). Добавляет, переименовывает и удаляет тот, у
  кого право `manage_expressions`; до 500 обычных и 500 анимированных в сообществе.

  Ставит эмодзи всякий, кто состоит в его сообществе, — в любом канале и в личных (Р61). Ядро
  проверяет это при отправке и правке (`own_content/2`: чужой или удалённый эмодзи становится
  `:name:`) и при реакции (`reaction_key/2`).

  Путь картинки — как у картинок сообщества (`Kitsulan.Files.ImageFields`): ссылка в Kitsunebi до
  процесса сообщества (`ref/1`), запись и отпуск лишних ссылок — в транзакции структуры.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Repo, Snowflake}
  alias Kitsulan.Guilds.{Emoji, Guild, Member, Permissions, State}

  @max_per_kind 500
  @max_bytes 512 * 1024
  @max_batch 50
  @name ~r/^[A-Za-z0-9_]{2,32}$/
  # Свой эмодзи в тексте и в ключе реакции; id — 19 цифр, чтобы влезть в bigint.
  @markup ~r/<(a?):(\w{1,32}):(\d{1,19})>/
  @exact ~r/^<(a?):(\w{1,32}):(\d{1,19})>$/

  @doc "Предел картинки эмодзи — для паспорта загрузки."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @spec max_batch() :: pos_integer()
  def max_batch, do: @max_batch

  # --- До процесса сообщества ---

  @doc """
  Имена и ссылки на картинки новых эмодзи: `{готовые, отказы}`. Готовый — с именем, картинкой и
  анимацией по Kitsunebi; отказ — `{имя, ошибка}`, его ссылка уже снята.
  """
  @spec ref([%{name: String.t(), blake3: binary()}]) ::
          {[%{name: String.t(), blake3: binary(), animated: boolean()}],
           [{String.t(), Error.t()}]}
  def ref(items) do
    {ready, failed} =
      Enum.reduce(items, {[], []}, fn item, {ready, failed} ->
        with {:ok, name} <- check_name(item.name),
             :ok <- check_hash(item.blake3),
             {:ok, image} <- Files.profile_image(item.blake3, @max_bytes, "blake3") do
          {[%{name: name, blake3: item.blake3, animated: image.animated} | ready], failed}
        else
          {:error, error} -> {ready, [{item.name, error} | failed]}
        end
      end)

    {Enum.reverse(ready), Enum.reverse(failed)}
  end

  # --- Команды структуры (процесс сообщества, `Kitsulan.Guilds.Server.run_structure/2`) ---

  @doc """
  Добавить готовые эмодзи: ответ — `{добавленные, отказы}`. Имя занято или предел вида достигнут —
  отказ у этого эмодзи, его ссылка отпускается в той же транзакции.
  """
  def create(%State{} = state, actor, ready) do
    with :ok <- may_manage(state, actor) do
      start = {[], [], kind_counts(state), MapSet.new(Map.values(state.emojis), & &1.name)}

      {created, refused, _counts, _names} =
        Enum.reduce(ready, start, fn item, {created, refused, counts, names} ->
          kind = if item.animated, do: :animated, else: :static

          cond do
            MapSet.member?(names, item.name) ->
              error = Error.invalid("name", "эмодзи «#{item.name}» уже есть")
              {created, [{item, error} | refused], counts, names}

            counts[kind] >= @max_per_kind ->
              error = Error.new(:limit_exceeded, "предел эмодзи в сообществе: #{@max_per_kind}")
              {created, [{item, error} | refused], counts, names}

            true ->
              emoji =
                Repo.insert!(%Emoji{
                  id: Snowflake.next_id(),
                  guild_id: state.guild.id,
                  name: item.name,
                  blake3: item.blake3,
                  animated: item.animated,
                  creator_id: actor
                })

              {[emoji | created], refused, Map.update!(counts, kind, &(&1 + 1)),
               MapSet.put(names, item.name)}
          end
        end)

      Files.release_profile_images!(for {item, _error} <- refused, do: item.blake3)
      created = Enum.reverse(created)
      failed = for {item, error} <- Enum.reverse(refused), do: {item.name, error}
      state = %{state | emojis: Map.merge(state.emojis, Map.new(created, &{&1.id, &1}))}
      events = if created == [], do: [], else: [{:emojis_updated, list(state)}]
      {:ok, {created, failed}, state, events}
    end
  end

  @doc "Переименовать."
  def update(%State{} = state, actor, emoji_id, name) do
    with :ok <- may_manage(state, actor),
         {:ok, emoji} <- fetch(state, emoji_id),
         {:ok, name} <- check_name(name) do
      cond do
        name == emoji.name ->
          {:ok, emoji, state, []}

        Enum.any?(Map.values(state.emojis), &(&1.name == name)) ->
          {:error, Error.invalid("name", "эмодзи «#{name}» уже есть")}

        true ->
          updated = emoji |> Ecto.Changeset.change(name: name) |> Repo.update!()
          state = put_in(state.emojis[updated.id], updated)
          {:ok, updated, state, [{:emojis_updated, list(state)}]}
      end
    end
  end

  @doc "Удалить; картинка — в очередь снятия ссылок той же транзакцией."
  def delete(%State{} = state, actor, emoji_id) do
    with :ok <- may_manage(state, actor),
         {:ok, emoji} <- fetch(state, emoji_id) do
      Repo.delete!(emoji)
      Files.release_profile_images!([emoji.blake3])
      state = %{state | emojis: Map.delete(state.emojis, emoji.id)}
      {:ok, :deleted, state, [{:emojis_updated, list(state)}]}
    end
  end

  @doc "Право на эмодзи сообщества — паспорт загрузки до неё (как `may_set_icon`)."
  def may_upload(%State{} = state, actor) do
    with :ok <- may_manage(state, actor), do: {:ok, :ok, state, []}
  end

  @doc "Список для настроек — участнику сообщества."
  def list_for(%State{} = state, actor) do
    if Map.has_key?(state.members, actor),
      do: {:ok, list(state), state, []},
      else: {:error, Error.new(:not_found, "гильдия не найдена")}
  end

  @doc "Эмодзи сообщества по порядку добавления."
  @spec list(State.t()) :: [Emoji.t()]
  def list(%State{emojis: emojis}), do: emojis |> Map.values() |> Enum.sort_by(& &1.id)

  # --- Кто может ставить (Р61) ---

  @doc """
  Текст сообщения со своими эмодзи: доступные — в каноническом виде (имя и анимация из сообщества),
  чужие и удалённые — `:name:`.
  """
  @spec own_content(String.t(), non_neg_integer()) :: String.t()
  def own_content(content, user_id) do
    case Regex.scan(@markup, content) do
      [] ->
        content

      found ->
        usable = usable(user_id, Enum.map(found, fn [_, _, _, id] -> String.to_integer(id) end))

        Regex.replace(@markup, content, fn _whole, _animated, name, id ->
          case usable[String.to_integer(id)] do
            nil -> ":#{name}:"
            emoji -> markup(emoji)
          end
        end)
    end
  end

  @doc """
  Ключ реакции своим эмодзи: `<:name:id>` от клиента → по эмодзи из сообщества, если человек может
  его ставить. Не своё — `:not_custom`.
  """
  @spec reaction_key(String.t(), non_neg_integer()) ::
          {:ok, String.t()} | :not_custom | {:error, Error.t()}
  def reaction_key(text, user_id) do
    with {:ok, id} <- custom_id(text) do
      case usable(user_id, [id]) do
        %{^id => emoji} ->
          {:ok, markup(emoji)}

        _ ->
          {:error,
           Error.invalid("emoji", "такого эмодзи нет или вы не состоите в его сообществе")}
      end
    end
  end

  @doc "id своего эмодзи из `<:name:id>`; иначе `:not_custom`."
  @spec custom_id(String.t()) :: {:ok, pos_integer()} | :not_custom
  def custom_id(text) do
    case Regex.run(@exact, text) do
      [_, _, _, id] -> {:ok, String.to_integer(id)}
      nil -> :not_custom
    end
  end

  @doc "Картинка эмодзи по id для `GET /emojis/{id}`; эмодзи нет или сообщество удалено — `nil`."
  @spec image(non_neg_integer()) :: binary() | nil
  def image(emoji_id) do
    Repo.one(
      from e in Emoji,
        join: g in Guild,
        on: g.id == e.guild_id,
        where: e.id == ^emoji_id and is_nil(g.deleted_at),
        select: e.blake3
    )
  end

  defp usable(_user_id, []), do: %{}

  defp usable(user_id, ids) do
    from(e in Emoji,
      join: g in Guild,
      on: g.id == e.guild_id and is_nil(g.deleted_at),
      join: m in Member,
      on: m.guild_id == e.guild_id and m.user_id == ^user_id,
      where: e.id in ^Enum.uniq(ids)
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp markup(%Emoji{} = emoji),
    do: "<#{if emoji.animated, do: "a", else: ""}:#{emoji.name}:#{emoji.id}>"

  # --- Проверки ---

  defp may_manage(state, actor) do
    cond do
      not Map.has_key?(state.members, actor) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      Permissions.has?(Permissions.in_guild(state, actor), :manage_expressions) ->
        :ok

      true ->
        {:error, Error.new(:permission_denied, "нет права manage_expressions")}
    end
  end

  defp fetch(state, emoji_id) do
    case state.emojis[emoji_id] do
      nil -> {:error, Error.new(:not_found, "эмодзи не найден")}
      emoji -> {:ok, emoji}
    end
  end

  defp check_name(name) do
    if is_binary(name) and Regex.match?(@name, name),
      do: {:ok, name},
      else: {:error, Error.invalid("name", "имя эмодзи: 2–32 символа, латиница, цифры и _")}
  end

  defp check_hash(<<_::binary-size(32)>>), do: :ok
  defp check_hash(_other), do: {:error, Error.invalid("blake3", "32 байта BLAKE3")}

  defp kind_counts(state) do
    Enum.reduce(Map.values(state.emojis), %{static: 0, animated: 0}, fn emoji, counts ->
      Map.update!(counts, if(emoji.animated, do: :animated, else: :static), &(&1 + 1))
    end)
  end
end
