defmodule Kitsulan.Guilds.Expressions do
  @moduledoc """
  Общее у своих эмодзи и стикеров сообщества (Р292): право `manage_expressions`, ссылка на картинку
  в `kitsulan:instance` с пределом 512 КиБ и анимацией по Kitsunebi, «можно ли ставить» (состоишь в
  сообществе, Р61) и картинка по id для `GET /emojis/{id}` и `GET /stickers/{id}`. Свои правила —
  в `Kitsulan.Guilds.Emojis` и `Kitsulan.Guilds.Stickers`.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Repo}
  alias Kitsulan.Guilds.{Guild, Member, Permissions, State}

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
