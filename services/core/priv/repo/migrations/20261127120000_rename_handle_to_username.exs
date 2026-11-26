defmodule Kitsulan.Repo.Migrations.RenameHandleToUsername do
  use Ecto.Migration

  # Ш5.2в: «handle» во всём называется «имя пользователя», `username` (Р81).
  # Заодно — когда сменён секрет способа входа: у пароля это «пароль сменён»
  # в учётной записи; прежним строкам — время их последнего изменения.
  def change do
    rename table(:users), :handle, to: :username

    execute "ALTER INDEX users_handle_index RENAME TO users_username_index",
            "ALTER INDEX users_username_index RENAME TO users_handle_index"

    alter table(:credentials) do
      add :secret_changed_at, :utc_datetime_usec
    end

    execute "UPDATE credentials SET secret_changed_at = updated_at", ""
  end
end
