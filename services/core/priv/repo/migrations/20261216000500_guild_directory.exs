defmodule Kitsulan.Repo.Migrations.GuildDirectory do
  use Ecto.Migration

  def change do
    create table(:guild_directory, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), primary_key: true
      add :version, :bigint, null: false
      add :status, :string, null: false
      add :description, :text, null: false
      add :category, :string, null: false
      add :language, :string, null: false
      add :tags, {:array, :string}, null: false
      add :search_text, :text, null: false
    end

    create index(:guild_directory, [:status, :guild_id])
  end
end
