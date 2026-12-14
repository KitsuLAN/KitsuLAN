defmodule Kitsulan.Repo.Migrations.RoleHoistPosition do
  use Ecto.Migration

  def change do
    alter table(:roles) do
      add :hoist_position, :integer
    end
  end
end
