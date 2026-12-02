defmodule Kitsulan.Repo.Migrations.InstanceImages do
  use Ecto.Migration

  # Визитка инстанса (Р111, Р291): значок и фон экрана входа — BLAKE3 картинок в
  # `kitsulan:instance`.
  def change do
    alter table(:instance_settings) do
      add :icon_blake3, :blake3
      add :background_blake3, :blake3
    end
  end
end
