defmodule Kitsulan.Repo.Migrations.Mutations do
  use Ecto.Migration

  # Мутации клиентов (Ш5.3г, Р89): ключ идемпотентности — человек, клиент и id
  # мутации; хранится ответ (`MutationResult`), срок — дни журнала (Р38).
  def change do
    create table(:mutations, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      # 0 — устройство сессии этого клиента.
      add :client_id, :bigint, primary_key: true
      add :mutation_id, :bigint, primary_key: true
      add :kind, :text, null: false

      # `gateway.v1.MutationResult` в бинарном виде: повтор отдаёт его как есть.
      add :result, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:mutations, [:inserted_at])
  end
end
