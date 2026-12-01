defmodule Kitsulan.Repo.Migrations.RoleIcons do
  use Ecto.Migration

  # Значок роли (Р292): картинка в `kitsulan:instance` или Unicode-эмодзи — одно из двух.
  def change do
    alter table(:roles) do
      add :icon_blake3, :binary
      add :unicode_emoji, :text, null: false, default: ""
    end
  end
end
