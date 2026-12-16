defmodule Kitsulan.Guilds.Forum do
  @moduledoc """
  Настройки форума и медиаканала. Процесс сообщества применяет правку к текущей
  версии списка и сохраняет настройки вместе с остальными полями канала.
  """
  use Ecto.Schema
  alias Kitsulan.Error
  alias Kitsulan.Threads.ForumTag

  @primary_key false
  embedded_schema do
    field :layout, :integer, default: 0
    field :sort, :integer, default: 0
    field :match_all, :boolean, default: false
    field :feedback, :boolean, default: false
    field :require_tag, :boolean, default: false
    field :hide_downloads, :boolean, default: false
    field :emoji_id, :integer, default: 0
    field :emoji_name, :string, default: ""
    embeds_many :tags, ForumTag, on_replace: :delete
  end

  def forum?(kind), do: kind in [:forum, :media]
  def default(:media), do: %__MODULE__{layout: 2}
  def default(:forum), do: %__MODULE__{}
  def default(_), do: nil
  def topic_limit(kind), do: if(forum?(kind), do: 4096, else: 1024)

  # Правила и медленный режим применимы к постам. Сам канал не становится чатом.
  def supports_chat_settings?(kind), do: forum?(kind) or Kitsulan.Guilds.Channel.chat?(kind)

  def apply_settings(kind, current, nil, _), do: {:ok, current || default(kind)}

  def apply_settings(kind, _, _, _) when kind not in [:forum, :media],
    do: {:error, Error.invalid("forum", "нужен форум или медиаканал")}

  def apply_settings(kind, current, patch, emojis) do
    old = current || default(kind)

    fields =
      Map.take(patch, [
        :layout,
        :sort,
        :match_all,
        :require_tag,
        :hide_downloads,
        :emoji_id,
        :emoji_name
      ])

    updated = struct!(old, Map.reject(fields, fn {_, value} -> is_nil(value) end))

    with :ok <- validate(kind, old, updated, emojis),
         {:ok, tags} <- change_tags(old.tags, patch[:tag_change], emojis) do
      {:ok, %{updated | tags: tags}}
    end
  end

  defp validate(kind, old, settings, emojis) do
    cond do
      settings.layout not in 0..2 or (kind == :media and settings.layout != 2) ->
        {:error, Error.invalid("forum.layout", "неподходящий вид отображения канала")}

      settings.sort not in 0..1 ->
        {:error, Error.invalid("forum.sort", "неизвестный порядок постов")}

      settings.hide_downloads and kind != :media ->
        {:error, Error.invalid("forum.hide_downloads", "только для медиаканала")}

      settings.emoji_id != 0 and settings.emoji_name != "" ->
        {:error, Error.invalid("forum.default_reaction", "выберите один эмодзи")}

      String.length(settings.emoji_name) > 64 ->
        {:error, Error.invalid("forum.default_reaction", "не больше 64 символов")}

      settings.emoji_id not in [0, old.emoji_id] and not Map.has_key?(emojis, settings.emoji_id) ->
        {:error, Error.invalid("forum.default_reaction", "нет такого эмодзи в сообществе")}

      true ->
        :ok
    end
  end

  defp change_tags(tags, nil, _), do: {:ok, tags}

  defp change_tags(tags, {:available_tags, list}, emojis),
    do: ForumTag.prepare(tags, list, emojis)

  defp change_tags(tags, {:add_tag, %{id: 0} = tag}, emojis),
    do: ForumTag.prepare(tags, tags ++ [tag], emojis)

  defp change_tags(tags, {:update_tag, %{id: id} = tag}, emojis),
    do: edit_tag(tags, id, emojis, &List.replace_at(tags, &1, tag))

  defp change_tags(tags, {:delete_tag, id}, emojis),
    do: edit_tag(tags, id, emojis, &List.delete_at(tags, &1))

  defp change_tags(_, _, _), do: {:error, Error.invalid("forum", "некорректная операция с тегом")}

  defp edit_tag(tags, id, emojis, edit) do
    case Enum.find_index(tags, &(&1.id == id)) do
      nil -> {:error, Error.invalid("forum", "нет такого тега в канале")}
      i -> ForumTag.prepare(tags, edit.(i), emojis)
    end
  end
end
