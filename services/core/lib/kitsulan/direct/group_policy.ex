defmodule Kitsulan.Direct.GroupPolicy do
  @moduledoc """
  1.11а. Правила состава групповых ЛС. Проверять на текущем составе
  в момент добавления. Отказ не раскрывает пару с блокировкой.
  """
  alias Kitsulan.{Instance, Relationships}
  alias Kitsulan.Direct.Privacy

  def create(actor, [_, _ | _] = invited), do: add(actor, [actor], invited)
  def create(_, _), do: {:error, :invalid_members}

  def add(actor, members, invited) do
    all = members ++ invited

    cond do
      actor not in members -> {:error, :denied}
      length(all) > Instance.group_dm_limit() -> {:error, :limit}
      invited == [] or length(Enum.uniq(all)) != length(all) -> {:error, :invalid_members}
      Relationships.blocks_group_addition?(members, invited) -> {:error, :denied}
      Enum.all?(invited, &Privacy.can_add_to_group?(actor, &1)) -> :ok
      true -> {:error, :denied}
    end
  end

  # Новый период участия получает собственную нижнюю границу, включая
  # повторное вступление. Изменение политики не пересчитывает старые границы.
  def history_floor(:all, _join_id), do: 0
  def history_floor(:since_join, join_id) when is_integer(join_id) and join_id > 0, do: join_id
  def default_history, do: :since_join

  # Порядок вступления назначает писатель группы. Участник, вернувшийся
  # после выхода, получает новый номер. Последний выход закрывает группу.
  def successor(remaining) do
    case Enum.min_by(remaining, &{&1.join_id, &1.user_id}, fn -> nil end) do
      nil -> nil
      member -> member.user_id
    end
  end
end
