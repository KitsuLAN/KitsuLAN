defmodule Kitsulan.Guilds.Heirs do
  @moduledoc """
  Наследники сообщества (Р288). Владелец задаёт очередь до трёх участников (`Guild.heir_ids`) и
  срок отсутствия (`Guild.inherit_after_days`: 30, 90, 180 дней или 0 — не передавать за
  отсутствие). Очередь видят все участники; наследник может отказаться; ушедший из сообщества
  уходит и из очереди (`Kitsulan.Guilds`).

  **Наследование** — команда процесса сообщества (`Kitsulan.Guilds.Commands.inherit/2`): владельцем
  становится первый в очереди, кто ещё действующий участник; остальные остаются наследниками нового
  владельца. Повод перепроверяется в самой команде — так владелец, вошедший или включённый за миг до
  неё, сообщество не теряет. Поводы:

  - `:owner_deleted` — владелец удаляет учётную запись и срок вышел (`Kitsulan.Identity.Deletion`);
  - `:owner_inactive` — владелец не был дольше срока сообщества (уборка, `sweep/0`);
  - `:owner_deactivated` — администратор инстанса отключил владельца больше 7 дней назад (уборка).

  Нет действующего наследника — владение остаётся, где было.
  """

  import Ecto.Query

  alias Kitsulan.{Guilds, Repo}
  alias Kitsulan.Guilds.{Guild, Member}
  alias Kitsulan.Identity.User

  @days [0, 30, 90, 180]
  @max_heirs 3
  @deactivated_days 7
  @bot_flag Bitwise.bsl(1, 1)

  @type reason :: :owner_deleted | :owner_inactive | :owner_deactivated

  @doc "Допустимые сроки отсутствия, дней; 0 — не передавать за отсутствие."
  @spec days() :: [non_neg_integer()]
  def days, do: @days

  @spec max_heirs() :: pos_integer()
  def max_heirs, do: @max_heirs

  @doc """
  Кто из этих людей может наследовать: не бот, не отключён, не удаляет и не удалил учётную
  запись. Участие в сообществе проверяет вызывающий.
  """
  @spec eligible([non_neg_integer()]) :: MapSet.t(non_neg_integer())
  def eligible([]), do: MapSet.new()

  def eligible(user_ids) do
    from(u in User,
      where:
        u.id in ^user_ids and is_nil(u.deactivated_at) and is_nil(u.self_disabled_at) and
          is_nil(u.deletion_at) and
          is_nil(u.deleted_at) and fragment("(? & ?) = 0", u.flags, ^@bot_flag),
      select: u.id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Сообщества человека, где нет действующего наследника: удалить учётную запись нельзя (Р287)."
  @spec owned_without_heir(non_neg_integer()) :: [non_neg_integer()]
  def owned_without_heir(user_id) do
    from(g in Guild,
      where: g.owner_id == ^user_id and is_nil(g.deleted_at),
      select: {g.id, g.heir_ids},
      order_by: g.id
    )
    |> Repo.all()
    |> Enum.reject(fn {guild_id, heir_ids} -> has_heir?(guild_id, heir_ids) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp has_heir?(_guild_id, []), do: false

  defp has_heir?(guild_id, heir_ids) do
    members =
      Repo.all(
        from m in Member,
          where: m.guild_id == ^guild_id and m.user_id in ^heir_ids,
          select: m.user_id
      )

    MapSet.size(eligible(members)) > 0
  end

  @doc "Держится ли ещё повод передать владение от `owner_id` (перепроверка в команде)."
  @spec reason_holds?(reason(), non_neg_integer(), Guild.t()) :: boolean()
  def reason_holds?(reason, owner_id, guild) do
    now = DateTime.utc_now()

    case {reason, Repo.get(User, owner_id)} do
      {:owner_deleted, %User{deleted_at: %DateTime{}}} ->
        true

      {:owner_deleted, %User{deletion_at: %DateTime{} = at}} ->
        DateTime.compare(at, now) != :gt

      {:owner_inactive, %User{last_active_at: %DateTime{} = at}} ->
        guild.inherit_after_days > 0 and
          DateTime.diff(now, at) >= guild.inherit_after_days * 86_400

      {:owner_deactivated, %User{deactivated_at: %DateTime{} = at}} ->
        DateTime.diff(now, at) >= @deactivated_days * 86_400

      _ ->
        false
    end
  end

  @doc """
  Повод в журнале сообщества — кодом (Р328): текст на языке сервера пишет панель
  (`KitsulanWeb.Admin.Text.audit_reason/2`), в базу он не попадает (Р318).
  """
  @spec code(reason()) :: String.t()
  def code(reason) when reason in [:owner_deleted, :owner_inactive, :owner_deactivated],
    do: Atom.to_string(reason)

  @doc """
  Уборка (раз в час): сообщества с очередью, чей владелец не был дольше срока или отключён дольше
  7 дней, — наследникам. Сколько передано.
  """
  @spec sweep() :: non_neg_integer()
  def sweep do
    deactivated_before = DateTime.add(DateTime.utc_now(), -@deactivated_days * 86_400, :second)

    from(g in Guild,
      join: u in User,
      on: u.id == g.owner_id,
      where: is_nil(g.deleted_at) and g.heir_ids != ^[],
      where:
        (g.inherit_after_days > 0 and
           u.last_active_at < fragment("now() - make_interval(days => ?)", g.inherit_after_days)) or
          u.deactivated_at < ^deactivated_before,
      select: {g.id, not is_nil(u.deactivated_at)}
    )
    |> Repo.all()
    |> Enum.count(fn {guild_id, deactivated?} ->
      # Отключён недавно, но и не был давно — тогда передаёт отсутствие.
      reasons =
        if deactivated?, do: [:owner_deactivated, :owner_inactive], else: [:owner_inactive]

      Enum.any?(reasons, fn reason ->
        match?({:ok, heir} when is_integer(heir), Guilds.inherit(guild_id, reason))
      end)
    end)
  end
end
