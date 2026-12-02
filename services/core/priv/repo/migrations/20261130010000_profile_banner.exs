defmodule Kitsulan.Repo.Migrations.ProfileBanner do
  use Ecto.Migration

  # Баннер профиля (30.11) — рядом с аватаром, в неймспейсе `kitsulan:instance` Kitsunebi (Р22).
  def change do
    alter table(:users) do
      add :banner_blake3, :blake3
    end
  end
end
