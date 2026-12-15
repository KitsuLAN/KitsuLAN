defmodule Kitsulan.Repo.Migrations.SavedMedia do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      add :max_saved_media, :integer, null: false, default: 200
    end

    create constraint(:instance_settings, :saved_media_limit,
             check: "max_saved_media BETWEEN 1 AND 10000"
           )

    create table(:saved_media, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :alt_text, :text, null: false
      add :tags, {:array, :text}, null: false
      add :file, :map, null: false
      add :blake3, :binary, null: false
      add :size, :bigint, null: false
      add :adult, :boolean, null: false
    end

    create unique_index(:saved_media, [:user_id, :blake3])
  end
end
