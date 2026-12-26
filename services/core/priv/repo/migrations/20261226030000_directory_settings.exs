defmodule Kitsulan.Repo.Migrations.DirectorySettings do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      add :directory_applications_paused, :boolean, null: false, default: false
    end
  end
end
