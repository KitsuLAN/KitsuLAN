defmodule Kitsulan.Repo.Migrations.PlacementPolicy do
  use Ecto.Migration

  # Политика размещения (Ш6е, Р241, Р245–Р249): правила одной строкой со списком и версией — правятся
  # целиком, как главная (Р113). И отметка «вне квоты» в учёте больших файлов.
  def change do
    create table(:placement_policy, primary_key: false) do
      add :id, :smallint, primary_key: true
      add :version, :bigint, null: false, default: 0
      add :rules, {:array, :map}, null: false, default: []
    end

    create constraint(:placement_policy, :single_row, check: "id = 1")

    alter table(:held_files) do
      add :outside_quota, :boolean, null: false, default: false
    end
  end
end
