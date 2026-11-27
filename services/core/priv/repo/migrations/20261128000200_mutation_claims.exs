defmodule Kitsulan.Repo.Migrations.MutationClaims do
  use Ecto.Migration

  # Заявка до исполнения и отпечаток тела (разбор Chatto, вопрос 1): строка
  # мутации появляется до выполнения команды (`result` пуст — выполняется),
  # повтор с другим телом под тем же id узнаётся по отпечатку.
  def change do
    alter table(:mutations) do
      add :request_hash, :binary, null: false, default: ""
      modify :result, :binary, null: true, from: {:binary, null: false}
    end
  end
end
