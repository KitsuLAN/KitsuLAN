defmodule Kitsulan.Repo.Migrations.DirectoryPreview do
  use Ecto.Migration

  def change do
    alter table(:guild_directory) do
      add :preview_channel_id, :bigint
      add :preview_name, :text
      add :preview_kind, :text
    end
  end
end
