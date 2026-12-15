defmodule Kitsulan.Repo.Migrations.SharedThemes do
  use Ecto.Migration

  def change do
    create table(:shared_themes, primary_key: false) do
      add :code, :text, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :digest, :binary, null: false
      add :css, :text, null: false
      add :size_bytes, :integer, null: false
      add :created_at_ms, :bigint, null: false
    end

    create unique_index(:shared_themes, [:user_id, :digest])

    create constraint(:shared_themes, :shared_theme_size,
             check: "size_bytes BETWEEN 1 AND 8388608 AND size_bytes = octet_length(css)"
           )
  end
end
