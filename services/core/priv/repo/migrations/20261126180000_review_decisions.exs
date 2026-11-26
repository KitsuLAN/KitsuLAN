defmodule Kitsulan.Repo.Migrations.ReviewDecisions do
  use Ecto.Migration

  # Ш4.5: решения по разбору критики Discord — публичный архив (Р40, Р47),
  # NSFW (Р41), история правок (Р42, Р48), медленный режим и пауза инвайтов
  # (Р44); настройки аккаунта (Р46).
  def change do
    alter table(:channels) do
      add :public_archive, :boolean, null: false, default: false
      # Открыто начиная с этого момента; 0 — вся история.
      add :public_since_ms, :bigint, null: false, default: 0
      add :nsfw, :boolean, null: false, default: false
      add :slowmode_ms, :integer, null: false, default: 0
    end

    alter table(:guilds) do
      add :invites_paused, :boolean, null: false, default: false
    end

    # Прежние версии сообщения; уходят вместе с ним.
    create table(:message_revisions, primary_key: false) do
      add :message_id, references(:messages, type: :bigint, on_delete: :delete_all), null: false
      add :content, :text, null: false

      # Когда этот текст появился: создание сообщения или прошлая правка.
      add :created_at, :utc_datetime_usec, null: false
    end

    create index(:message_revisions, [:message_id, :created_at])

    create table(:user_settings, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :nsfw_display, :smallint, null: false, default: 0
      add :updated_at_ms, :bigint, null: false, default: 0
    end
  end
end
