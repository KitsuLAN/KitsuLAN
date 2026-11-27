defmodule Kitsulan.Repo.Migrations.GuildJoinFromHome do
  use Ecto.Migration

  # Вход с главной инстанса (Ш5.4а, Р114): согласие сообщества, `manage_guild`.
  def change do
    alter table(:guilds) do
      add :join_from_home, :boolean, null: false, default: false
    end
  end
end
