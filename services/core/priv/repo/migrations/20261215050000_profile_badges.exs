defmodule Kitsulan.Repo.Migrations.ProfileBadges do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :hide_admin_badge, :boolean, null: false, default: false
    end
  end
end
