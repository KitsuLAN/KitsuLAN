defmodule Kitsulan.Repo.Migrations.SelfDisable do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :self_disabled_at, :utc_datetime_usec
    end

    alter table(:devices) do
      add :reactivation_until, :utc_datetime_usec
    end
  end
end
