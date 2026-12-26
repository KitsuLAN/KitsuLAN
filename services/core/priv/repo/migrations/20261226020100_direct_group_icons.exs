defmodule Kitsulan.Repo.Migrations.DirectGroupIcons do
  use Ecto.Migration

  def change do
    alter table(:direct_groups) do
      add :icon_webp, :binary
    end
  end
end
