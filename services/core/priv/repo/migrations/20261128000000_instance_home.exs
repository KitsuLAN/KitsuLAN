defmodule Kitsulan.Repo.Migrations.InstanceHome do
  use Ecto.Migration

  # Главная инстанса (Ш5.4а, Р112): одна строка — версия и страница целиком
  # (`home.v1.HomePage`); визитка инстанса до входа (Р111).
  def change do
    create table(:instance_home, primary_key: false) do
      add :id, :smallint, primary_key: true
      add :version, :bigint, null: false, default: 0
      add :page, :binary, null: false
      add :updated_by, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:instance_home, :single_row, check: "id = 1")
    create index(:instance_home, [:updated_by])

    alter table(:instance_settings) do
      add :description, :text, null: false, default: ""
    end
  end
end
