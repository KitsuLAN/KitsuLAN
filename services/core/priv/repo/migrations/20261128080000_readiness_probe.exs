defmodule Kitsulan.Repo.Migrations.ReadinessProbe do
  use Ecto.Migration

  # `/readyz` (Ш9б): одна строка, которую проверка готовности переписывает — «база отвечает на
  # SELECT» ещё не значит «база пишет» (диск полон, только чтение).
  def change do
    create table(:readiness_probe, primary_key: false) do
      add :id, :smallint, primary_key: true
      add :checked_at, :utc_datetime_usec, null: false
    end

    create constraint(:readiness_probe, :single_row, check: "id = 1")
  end
end
