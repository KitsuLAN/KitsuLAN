defmodule Kitsulan.Repo.Migrations.GuildSecondFactorRequired do
  use Ecto.Migration

  # Требование второго фактора от модераторов (паритет 2.3, Р364): у участника без кода из приложения и без ключа
  # доступа сняты права модерации (`Kitsulan.Guilds.TwoFactor`). Есть ли второй фактор — из `credentials`.
  #
  # Совместимо с прежним кодом (Р354): колонка с умолчанием «не требовать».
  def up do
    execute "ALTER TABLE guilds ADD COLUMN second_factor_required boolean NOT NULL DEFAULT false"
  end

  def down do
    execute "ALTER TABLE guilds DROP COLUMN second_factor_required"
  end
end
