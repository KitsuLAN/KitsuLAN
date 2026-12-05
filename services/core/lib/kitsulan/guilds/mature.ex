defmodule Kitsulan.Guilds.Mature do
  @moduledoc """
  18+ и предупреждение о содержимом (паритет 2.3, Р364).

  - Канал 18+, если отмечен сам или отмечено всё сообщество; от категории не наследуется (Р41).
  - Предупреждение у канала — его своё, иначе сообщества.
  - Ветка — как её канал.

  Как показывать каналы 18+, решает настройка человека `nsfw_display` (Р41, Р82); возраст не проверяется.
  """
  import Ecto.Query, only: [from: 2]

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Guilds.{Channel, Guild}
  alias Kitsulan.Threads.Thread

  @warning_text_max 200

  @doc "Канал 18+."
  @spec adult?(map(), map()) :: boolean()
  def adult?(guild, channel), do: guild.nsfw or channel.nsfw

  @doc "Перед каналом — предупреждение о содержимом."
  @spec warned?(map(), map()) :: boolean()
  def warned?(guild, channel), do: guild.content_warning or channel.content_warning

  @doc "Канал или ветка 18+ — по базе, для команд вне процесса сообщества (пересылка)."
  @spec adult_channel?(non_neg_integer()) :: boolean()
  def adult_channel?(channel_id) do
    parent = from t in Thread, where: t.id == ^channel_id, select: t.parent_id

    Repo.one(
      from c in Channel,
        join: g in Guild,
        on: g.id == c.guild_id,
        where: c.id == ^channel_id or c.id in subquery(parent),
        select: c.nsfw or g.nsfw
    ) == true
  end

  @doc """
  Можно ли новостям канала `source` (`adult`, `warned` — по `adult?/2`, `warned?/2`) приходить в канал `target`
  сообщества `guild` — как у Fluxer: из 18+ — только в 18+, с предупреждением — в 18+ или с предупреждением.
  """
  @spec follow_rule(map(), map(), map()) :: :ok | {:error, Error.t()}
  def follow_rule(%{adult: adult, warned: warned}, guild, target) do
    cond do
      adult and not adult?(guild, target) ->
        {:error,
         Error.new(:permission_denied, "новости канала 18+ — только в канал 18+",
           reason: :follow_target_not_adult
         )}

      warned and not (adult?(guild, target) or warned?(guild, target)) ->
        {:error,
         Error.new(
           :permission_denied,
           "новости канала с предупреждением — только в канал с предупреждением",
           reason: :follow_target_needs_warning
         )}

      true ->
        :ok
    end
  end

  @doc "Текст предупреждения: края обрезаны, до 200 символов."
  @spec warning_text(String.t()) :: {:ok, String.t()} | {:error, Error.t()}
  def warning_text(text) do
    text = String.trim(text)

    if String.length(text) <= @warning_text_max,
      do: {:ok, text},
      else:
        {:error,
         Error.invalid(
           "content_warning_text",
           "текст предупреждения: до #{@warning_text_max} символов",
           reason: :too_long,
           params: %{max: @warning_text_max, unit: :chars}
         )}
  end
end
