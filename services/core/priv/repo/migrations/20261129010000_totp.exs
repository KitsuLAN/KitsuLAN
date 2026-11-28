defmodule Kitsulan.Repo.Migrations.Totp do
  use Ecto.Migration

  # Вход с кодом из приложения (Ш5.5а, Р153): последний принятый шаг TOTP — тот же код второй раз не
  # проходит; «администратору — обязательно» (П12) — настройка инстанса, по умолчанию выключена.
  def change do
    alter table(:credentials) do
      add :totp_step, :bigint
    end

    # Один TOTP на человека (вид 5 — identity.v1.CredentialKind).
    create unique_index(:credentials, [:user_id], where: "kind = 5", name: :credentials_user_totp)

    alter table(:instance_settings) do
      add :admin_totp_required, :boolean, null: false, default: false
    end
  end
end
