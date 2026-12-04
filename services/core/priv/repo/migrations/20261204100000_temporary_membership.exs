defmodule Kitsulan.Repo.Migrations.TemporaryMembership do
  use Ecto.Migration

  # Временное членство по инвайту (паритет 2.2, Р362): инвайт с `temporary` даёт участие с `temporary`; такого
  # участника удаляют, когда у него не осталось подключённых сессий; любая роль делает участие постоянным.
  #
  # Совместимо с прежним кодом (Р354): новые колонки со значением по умолчанию.
  def up do
    execute "ALTER TABLE guild_invites ADD COLUMN temporary boolean NOT NULL DEFAULT false"
    execute "ALTER TABLE members ADD COLUMN temporary boolean NOT NULL DEFAULT false"
    execute "CREATE INDEX members_temporary ON members (guild_id) WHERE temporary"
  end

  def down do
    execute "DROP INDEX members_temporary"
    execute "ALTER TABLE members DROP COLUMN temporary"
    execute "ALTER TABLE guild_invites DROP COLUMN temporary"
  end
end
