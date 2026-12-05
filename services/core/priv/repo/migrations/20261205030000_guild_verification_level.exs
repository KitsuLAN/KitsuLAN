defmodule Kitsulan.Repo.Migrations.GuildVerificationLevel do
  use Ecto.Migration

  # Уровень проверки сообщества (паритет 2.3, Р364, `Kitsulan.Guilds.Verification`): 0 — нет, 1 — низкий,
  # 2 — средний, 3 — высокий, как у Fluxer.
  #
  # Совместимо с прежним кодом (Р354): колонка с умолчанием «нет».
  def up do
    execute """
    ALTER TABLE guilds ADD COLUMN verification_level smallint NOT NULL DEFAULT 0
      CONSTRAINT verification_level CHECK (verification_level BETWEEN 0 AND 3)
    """
  end

  def down do
    execute "ALTER TABLE guilds DROP COLUMN verification_level"
  end
end
