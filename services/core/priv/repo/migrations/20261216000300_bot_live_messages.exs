defmodule Kitsulan.Repo.Migrations.BotLiveMessages do
  use Ecto.Migration

  def change do
    alter table(:application_bots) do
      add :requests_live, :boolean, null: false, default: false
    end

    alter table(:guild_bots) do
      add :live, :boolean, null: false, default: false
    end
  end
end
