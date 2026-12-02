defmodule Kitsulan.Repo.Migrations.CallMessages do
  use Ecto.Migration

  # Сообщение-звонок в личном канале (Р284): вид сообщения, кто был в голосе и когда звонок кончился.
  def change do
    alter table(:messages) do
      add :kind, :smallint, null: false, default: 0
      add :call_participant_ids, {:array, :bigint}, null: false, default: []
      add :call_ended_at, :timestamptz
    end

    # Обычное, звонок, версия релиза (Р284, Р307).
    create constraint(:messages, :kind, check: "kind IN (0, 1, 2)")
  end
end
