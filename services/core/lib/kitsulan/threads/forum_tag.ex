defmodule Kitsulan.Threads.ForumTag do
  @moduledoc """
  Теги форумов и медиаканалов. Порядок задаёт список канала, пост хранит только id.
  Права на сам канал и пост проверяет команда, здесь проверяются ограничения тегов.
  """

  alias Kitsulan.{Error, Snowflake}

  @max_tags 20
  @max_applied 5

  use Ecto.Schema
  @primary_key false
  embedded_schema do
    field :id, :integer, default: 0
    field :name, :string, default: ""
    field :moderated, :boolean, default: false
    field :emoji_id, :integer, default: 0
    field :emoji_name, :string, default: ""
  end

  @doc "Подготовить новый список. У нового тега id равен нулю, у прежнего сохраняется."
  def prepare(current, requested, emojis) do
    existing = Map.new(current, &{&1.id, &1})
    tags = Enum.map(requested, &%{&1 | name: String.trim(&1.name)})
    ids = for tag <- tags, tag.id != 0, do: tag.id

    cond do
      length(tags) > @max_tags ->
        invalid("в канале может быть не больше 20 тегов")

      length(Enum.uniq_by(tags, & &1.name)) != length(tags) ->
        invalid("имена тегов должны различаться")

      Enum.uniq(ids) != ids or Enum.any?(ids, &(not Map.has_key?(existing, &1))) ->
        invalid("неизвестный или повторный тег")

      true ->
        with :ok <- validate(tags, existing, emojis) do
          {:ok,
           Enum.map(tags, fn tag ->
             if tag.id == 0, do: %{tag | id: Snowflake.next_id()}, else: tag
           end)}
        end
    end
  end

  defp validate(tags, existing, emojis) do
    tags
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {tag, index}, :ok ->
      field = "available_tags.#{index}"

      # Удалённый из сообщества эмодзи не мешает редактировать другие теги.
      old = existing[tag.id]

      cond do
        String.length(tag.name) not in 1..50 ->
          {:halt, {:error, Error.invalid(field <> ".name", "имя тега от 1 до 50 символов")}}

        tag.emoji_id != 0 and tag.emoji_name != "" ->
          {:halt, {:error, Error.invalid(field, "у тега может быть только один эмодзи")}}

        String.length(tag.emoji_name) > 64 ->
          {:halt, {:error, Error.invalid(field <> ".emoji_name", "не больше 64 символов")}}

        tag.emoji_id != 0 and not match?(%{emoji_id: id} when id == tag.emoji_id, old) and
            not Map.has_key?(emojis, tag.emoji_id) ->
          {:halt, {:error, Error.invalid(field <> ".emoji_id", "нет такого эмодзи в сообществе")}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp invalid(text), do: {:error, Error.invalid("available_tags", text)}

  @doc "Проверить список тегов поста. При создании предыдущий список пуст."
  def resolve(tags, previous, requested, required?, moderator?) do
    available = Map.new(tags, &{&1.id, &1})
    stale = Enum.reject(previous, &Map.has_key?(available, &1))
    ids = Enum.uniq(requested) -- stale

    cond do
      length(requested) > @max_applied ->
        {:error, Error.invalid("applied_tags", "у поста может быть не больше пяти тегов")}

      Enum.any?(ids, &(not Map.has_key?(available, &1))) ->
        {:error, Error.invalid("applied_tags", "в канале нет такого тега")}

      not moderator? and
          Enum.any?(tags, fn tag ->
            tag.moderated and tag.id in previous != tag.id in ids
          end) ->
        {:error, Error.new(:permission_denied, "менять этот тег может только модератор веток")}

      required? and ids == [] ->
        if not moderator? and Enum.all?(tags, & &1.moderated),
          do: {:error, Error.new(:permission_denied, "нет доступных тегов для публикации")},
          else: {:error, Error.invalid("applied_tags", "выберите хотя бы один тег")}

      true ->
        {:ok, ids}
    end
  end
end
