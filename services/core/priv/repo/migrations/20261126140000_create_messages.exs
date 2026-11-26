defmodule Kitsulan.Repo.Migrations.CreateMessages do
  use Ecto.Migration

  # Ш4.1: сообщения, синхронизация канала по pts, прочитанное (Р19, Р37, Р38).
  def change do
    create table(:messages, primary_key: false) do
      # Snowflake: внутри канала строго растёт — по нему порядок и страницы истории.
      add :id, :bigint, primary_key: true
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all), null: false
      # NULL — личный канал (Ш4б).
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all)
      add :author_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :content, :text, null: false
      add :edited_at, :utc_datetime_usec

      # Время действия последней применённой правки (офлайн-действия, Р23).
      add :edit_issued_at_ms, :bigint, null: false, default: 0
      add :reply_to_id, :bigint
      add :mention_user_ids, {:array, :bigint}, null: false, default: []
      add :mention_role_ids, {:array, :bigint}, null: false, default: []
      add :mention_everyone, :boolean, null: false, default: false
      # Ключ идемпотентности автора; 0 — не задан.
      add :nonce, :bigint, null: false, default: 0

      # Изменение канала, которым сообщение появилось (SendMessageResponse.pts).
      add :created_pts, :bigint, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:messages, [:channel_id, :id])

    create unique_index(:messages, [:author_id, :nonce],
             where: "nonce <> 0",
             name: :messages_author_nonce
           )

    # Состояние потока канала: последний pts и последнее сообщение.
    create table(:channel_states, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :pts, :bigint, null: false, default: 0
      add :last_message_id, :bigint, null: false, default: 0
    end

    # Журнал изменений канала: одно изменение — один pts. Текст не хранится —
    # берётся из сообщений; удаление — надгробие со списком id.
    create table(:channel_changes, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :pts, :bigint, primary_key: true

      # 1 — сообщение создано или изменено, 2 — сообщения удалены.
      add :op, :smallint, null: false
      add :message_ids, {:array, :bigint}, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:channel_changes, [:inserted_at])

    create table(:read_states, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true

      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :last_read_message_id, :bigint, null: false, default: 0
      add :mention_count, :integer, null: false, default: 0
    end

    alter table(:instance_settings) do
      add :change_log_days, :integer, null: false, default: 30
    end
  end
end
