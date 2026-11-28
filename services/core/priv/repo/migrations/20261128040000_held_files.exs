defmodule Kitsulan.Repo.Migrations.HeldFiles do
  use Ecto.Migration

  # Большие файлы на узле (Ш6г, Р227–Р231): строка на вложение сообщения — чьё, в каком сообществе,
  # сколько байтов и до какого срока узел обязан держать копию; закреплённое — вне квот. По ним ядро
  # считает квоты человека и сообщества. И закреп в очереди снятия ссылок: его снимают до ссылки.
  def change do
    create table(:held_files) do
      add :user_id, :bigint, null: false
      # nil — личный канал: квоты сообщества нет.
      add :guild_id, :bigint
      add :channel_id, :bigint, null: false
      add :message_id, :bigint, null: false
      add :namespace, :text, null: false
      add :blake3, :binary, null: false
      add :size, :bigint, null: false
      add :until, :utc_datetime_usec, null: false
      add :pinned, :boolean, null: false, default: false
    end

    create index(:held_files, [:user_id, :until])
    create index(:held_files, [:guild_id, :until])
    create index(:held_files, [:channel_id, :message_id])

    alter table(:file_releases) do
      add :pinned, :boolean, null: false, default: false
    end
  end
end
