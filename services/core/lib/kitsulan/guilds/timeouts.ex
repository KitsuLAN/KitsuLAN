defmodule Kitsulan.Guilds.Timeouts do
  @moduledoc """
  Тайм-ауты участников (паритет 2.2), как у Fluxer. Пока тайм-аут идёт, у участника сняты права общаться
  (`Kitsulan.Guilds.Permissions`): писать и править, реакции, файлы, ветки, свой ник, голос; видеть каналы
  и читать историю он может. Ставит и снимает участник с `moderate_members` выше по ролям; себе, владельцу и
  администратору — нельзя; не дальше 365 дней.

  Хранится своей таблицей `member_timeouts`, а не в участии: тайм-аут держится, когда человек вышел или его
  исключили, и снова действует, когда он вернулся. В процессе сообщества — поле участника `timeout_until_ms`;
  истёкший проверка не считает (сравнение с часами), строку убирает проход `Kitsulan.Guilds.Expiry`.
  """

  use Ecto.Schema

  import Ecto.Query

  alias Kitsulan.{Error, Repo}

  @primary_key false
  schema "member_timeouts" do
    field :guild_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :until, :utc_datetime_usec
    field :reason, :string, default: ""
    field :set_by_id, :id
    field :inserted_at, :utc_datetime_usec, read_after_writes: true
  end

  @max_ms 365 * 24 * 60 * 60 * 1000
  @reason_chars 512

  @doc "Самый дальний срок тайм-аута от сейчас, мс."
  @spec max_ms() :: pos_integer()
  def max_ms, do: @max_ms

  @doc "Идёт ли тайм-аут до `until_ms` (0 — нет)."
  @spec active?(non_neg_integer()) :: boolean()
  def active?(until_ms), do: until_ms > System.os_time(:millisecond)

  @doc "Тайм-аут участника — живой или 0."
  @spec live(map()) :: non_neg_integer()
  def live(%{timeout_until_ms: until}) when is_integer(until),
    do: if(active?(until), do: until, else: 0)

  def live(_member), do: 0

  @doc "Живые тайм-ауты сообщества: user_id → до (мс)."
  @spec load(non_neg_integer(), [non_neg_integer()] | :all) :: %{
          non_neg_integer() => pos_integer()
        }
  def load(guild_id, user_ids \\ :all) do
    query =
      from t in __MODULE__,
        where: t.guild_id == ^guild_id and t.until > ^DateTime.utc_now(),
        select: {t.user_id, t.until}

    query = if user_ids == :all, do: query, else: where(query, [t], t.user_id in ^user_ids)

    Repo.all(query)
    |> Map.new(fn {user_id, until} -> {user_id, DateTime.to_unix(until, :millisecond)} end)
  end

  @doc "Живой тайм-аут человека в сообществе — для вернувшегося; нет — 0."
  @spec of(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def of(guild_id, user_id), do: Map.get(load(guild_id, [user_id]), user_id, 0)

  @doc "Поставить тайм-аут (в транзакции вызывающего)."
  def put!(guild_id, user_id, until_ms, reason, actor) do
    row = %__MODULE__{
      guild_id: guild_id,
      user_id: user_id,
      until: DateTime.from_unix!(until_ms * 1000, :microsecond),
      reason: String.slice(reason || "", 0, @reason_chars),
      set_by_id: actor
    }

    Repo.insert!(row,
      on_conflict: {:replace, [:until, :reason, :set_by_id]},
      conflict_target: [:guild_id, :user_id]
    )
  end

  @doc "Снять тайм-аут (в транзакции вызывающего)."
  def delete!(guild_id, user_id),
    do:
      Repo.delete_all(
        from t in __MODULE__, where: t.guild_id == ^guild_id and t.user_id == ^user_id
      )

  @doc "Истёкшие тайм-ауты: до `limit` пар {guild_id, user_id}."
  @spec expired(pos_integer()) :: [{non_neg_integer(), non_neg_integer()}]
  def expired(limit) do
    Repo.all(
      from t in __MODULE__,
        where: t.until <= ^DateTime.utc_now(),
        order_by: t.until,
        limit: ^limit,
        select: {t.guild_id, t.user_id}
    )
  end

  @doc "Убрать истёкший тайм-аут: строку, если срок и правда вышел."
  def delete_expired!(guild_id, user_id) do
    Repo.delete_all(
      from t in __MODULE__,
        where:
          t.guild_id == ^guild_id and t.user_id == ^user_id and t.until <= ^DateTime.utc_now()
    )
  end

  @doc "Ошибка действия под тайм-аутом."
  @spec error(non_neg_integer()) :: Error.t()
  def error(until_ms) do
    until = until_ms |> DateTime.from_unix!(:millisecond) |> DateTime.truncate(:second)

    Error.new(:permission_denied, "тайм-аут до #{DateTime.to_iso8601(until)}", reason: :timed_out)
  end
end
