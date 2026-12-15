defmodule Kitsulan.Repo.Migrations.UserNotes do
  use Ecto.Migration

  def change do
    create table(:user_notes, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :target_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :note, :text, null: false
    end

    create constraint(:user_notes, :user_note_length,
             check: "char_length(note) BETWEEN 1 AND 256"
           )
  end
end
