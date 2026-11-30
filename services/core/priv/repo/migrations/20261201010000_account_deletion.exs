defmodule Kitsulan.Repo.Migrations.AccountDeletion do
  use Ecto.Migration

  # Удаление учётной записи (Р92, Р287): когда она станет надгробием (вход до срока отменяет) и когда
  # стала.
  def change do
    alter table(:users) do
      add :deletion_at, :utc_datetime_usec
      add :deleted_at, :utc_datetime_usec
    end

    create index(:users, [:deletion_at], where: "deletion_at IS NOT NULL")
  end
end
