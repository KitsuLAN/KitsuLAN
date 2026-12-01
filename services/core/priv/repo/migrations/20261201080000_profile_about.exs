defmodule Kitsulan.Repo.Migrations.ProfileAbout do
  use Ecto.Migration

  # «О себе» и местоимения (Р293): в профиле, отдаются по запросу (`GetUserProfile`).
  def change do
    alter table(:users) do
      add :bio, :text, null: false, default: ""
      add :pronouns, :text, null: false, default: ""
    end
  end
end
