defmodule Kitsulan.Repo.Migrations.CredentialBackoff do
  use Ecto.Migration

  # Перебор пароля (Р151): неудачи подряд и до какого времени вход по паролю
  # закрыт — нарастающая пауза вместо блокировки учётной записи.
  def change do
    alter table(:credentials) do
      add :failed_attempts, :integer, null: false, default: 0
      add :locked_until, :utc_datetime_usec
    end
  end
end
