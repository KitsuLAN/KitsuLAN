defmodule Kitsulan.Repo.Migrations.SwarmV4 do
  use Ecto.Migration

  def up do
    # Сохраняем границы отзыва и историю поколений. Старые выдачи
    # больше не показываются как активные после перехода на v4.
    execute "UPDATE swarm_grants SET active=false, blocked=false, seq=seq+1, pending=true WHERE active"
  end

  def down, do: raise("Для возврата к v3 восстановите согласованный архив ядра и узла")
end
