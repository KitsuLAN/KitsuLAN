defmodule Kitsulan.Repo.Migrations.EntranceSounds do
  use Ecto.Migration

  def change do
    create table(:entrance_sounds, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :hash, :text, null: false
      add :duration_ms, :integer, null: false
      add :size_bytes, :integer, null: false
      add :created_at_ms, :bigint, null: false
      add :wav, :binary, null: false
    end

    create unique_index(:entrance_sounds, [:user_id, :id])

    create constraint(:entrance_sounds, :entrance_clip,
             check:
               "duration_ms BETWEEN 100 AND 5200 AND size_bytes = octet_length(wav) AND size_bytes <= 1048576"
           )

    create table(:entrance_plays, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :channel_id, :bigint, primary_key: true
      add :played_ms, :bigint, null: false
    end

    create table(:entrance_selections, primary_key: false) do
      add :user_id, :bigint, primary_key: true
      add :scope_id, :text, primary_key: true

      add :sound_id,
          references(:entrance_sounds,
            type: :bigint,
            with: [user_id: :user_id],
            on_delete: :delete_all
          ),
          null: false
    end
  end
end
