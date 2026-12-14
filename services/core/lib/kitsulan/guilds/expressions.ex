defmodule Kitsulan.Guilds.Expressions do
  @moduledoc """
  Общее у своих эмодзи и стикеров сообщества (Р292): право `manage_expressions`, ссылка на картинку
  в `kitsulan:instance` с пределом 512 КиБ и анимацией по Kitsunebi, «можно ли ставить» (состоишь в
  сообществе, Р61) и картинка по id для `GET /emojis/{id}` и `GET /stickers/{id}`. Свои правила —
  в `Kitsulan.Guilds.Emojis` и `Kitsulan.Guilds.Stickers`.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Repo}
  alias Kitsulan.Guilds.{Emoji, Guild, Member, Permissions, State, Sticker}

  @max_bytes 512 * 1024

  @doc "Предел картинки эмодзи и стикера — для паспорта загрузки."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc "Добавлять, менять и удалять эмодзи и стикеры — с правом `manage_expressions`."
  @spec may_manage(State.t(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def may_manage(%State{} = state, actor) do
    cond do
      not Map.has_key?(state.members, actor) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      Permissions.has?(Permissions.in_guild(state, actor), :manage_expressions) ->
        :ok

      true ->
        {:error, Error.new(:permission_denied, "нет права manage_expressions")}
    end
  end

  @doc "Ссылка на загруженную картинку: `{:ok, анимирована?}`; не подошла — ссылка снята."
  @spec ref_image(binary()) :: {:ok, boolean()} | {:error, Error.t()}
  def ref_image(<<_::binary-size(32)>> = hash) do
    with {:ok, image} <- Files.profile_image(hash, @max_bytes, "blake3"),
         do: {:ok, image.animated}
  end

  def ref_image(_other), do: {:error, Error.invalid("blake3", "32 байта BLAKE3")}

  # Метаданные не раскрывают хеш, автора или карточку сообщества.
  def metadata(expression) do
    with {:ok, query, flag} <- lookup(expression) do
      case Repo.one(from [item, g] in query, select: {item, field(g, ^flag)}) do
        nil -> not_found()
        {item, allowed} -> {:ok, item, allowed}
      end
    end
  end

  def source(expression, actor) do
    with {:ok, query, _} <- lookup(expression) do
      guild =
        Repo.one(
          from [_, g] in query,
            join: m in Member,
            on: m.guild_id == g.id and m.user_id == ^actor,
            select: g
        )

      if guild, do: {:ok, guild}, else: not_found()
    end
  end

  defp lookup({kind, id})
       when kind in [:emoji_id, :sticker_id] and id in 1..9_223_372_036_854_775_807 do
    {schema, flag} =
      case kind do
        :emoji_id -> {Emoji, :allow_emoji_cloning}
        :sticker_id -> {Sticker, :allow_sticker_cloning}
      end

    query =
      from item in schema,
        join: g in Guild,
        on: g.id == item.guild_id,
        where: item.id == ^id and is_nil(g.deleted_at)

    {:ok, query, flag}
  end

  defp lookup(_), do: {:error, Error.invalid("expression", "укажите эмодзи или стикер")}
  defp not_found, do: {:error, Error.new(:not_found, "источник не найден")}

  def clone_source(expression, target) do
    case metadata(expression) do
      {:ok, %{guild_id: ^target}, _} ->
        {:error, Error.invalid("guild_id", "выберите другое сообщество")}

      {:ok, _, false} ->
        field =
          if elem(expression, 0) == :emoji_id, do: "source_emoji_id", else: "source_sticker_id"

        message = "сообщество не разрешило копирование"
        {:error, Error.new(:permission_denied, message, field_violations: [{field, message}])}

      {:ok, item, true} ->
        {:ok, item}

      error ->
        error
    end
  end

  def limit_clones(target) do
    case Kitsulan.RateLimit.hit_shared({:expression_clone, target}, 10, 30_000) do
      :ok ->
        :ok

      {:error, ms} ->
        {:error,
         Error.new(:rate_limited, "до 10 копирований за 30 секунд на сообщество",
           reason: :too_frequent,
           retry_after_ms: ms,
           rate_limit_scope: :command
         )}
    end
  end

  # Подбираем имя внутри процесса назначения: параллельные команды видят предыдущие копии.
  def copy_name(name, items, max_length) do
    names = MapSet.new(Map.values(items), & &1.name)

    if MapSet.member?(names, name) do
      Enum.find_value(2..(MapSet.size(names) + 2), fn i ->
        suffix = "_#{i}"
        candidate = String.slice(name, 0, max_length - String.length(suffix)) <> suffix
        unless MapSet.member?(names, candidate), do: candidate
      end)
    else
      name
    end
  end

  @doc "Какие из `ids` человек может ставить: из сообществ, где он состоит (Р61); id → запись."
  @spec usable(module(), non_neg_integer(), [non_neg_integer()]) :: %{
          non_neg_integer() => struct()
        }
  def usable(_schema, _user_id, []), do: %{}

  def usable(schema, user_id, ids) do
    from(x in schema,
      join: g in Guild,
      on: g.id == x.guild_id and is_nil(g.deleted_at),
      join: m in Member,
      on: m.guild_id == x.guild_id and m.user_id == ^user_id,
      where: x.id in ^Enum.uniq(ids)
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @doc "Картинка по id; нет или сообщество удалено — `nil`."
  @spec image(module(), non_neg_integer()) :: binary() | nil
  def image(schema, id) do
    Repo.one(
      from x in schema,
        join: g in Guild,
        on: g.id == x.guild_id,
        where: x.id == ^id and is_nil(g.deleted_at),
        select: x.blake3
    )
  end

  @doc "Картинки стёртых уборкой сообществ — отпустить; строки уходят каскадом."
  @spec purged_images(module()) :: [binary()]
  def purged_images(schema) do
    Repo.all(
      from x in schema,
        join: g in Guild,
        on: g.id == x.guild_id,
        where: not is_nil(g.deleted_at),
        select: x.blake3
    )
  end
end
