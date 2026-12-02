defmodule Kitsulan.Repo.Migrations.MessageAttachments do
  use Ecto.Migration

  # Вложения сообщения (Ш6а, Р311): строка на файл, по порядку в сообщении, — сведения о файле в
  # Kitsunebi вместе с неймспейсом: по нему снимается ссылка, когда сообщение удаляют. Автор и
  # сообщество (nil — личный канал) — для квот больших файлов (Ш6г): сообщение и канал их не меняют.
  # Сообщение читает вложения списком через `message_views`. И очередь снятия ссылок: строка пишется в
  # той же транзакции, что удаление, и доносится до Kitsunebi фоном с повторами.
  def change do
    create table(:message_attachments, primary_key: false) do
      add :channel_id, :bigint, primary_key: true

      add :message_id,
          references(:messages,
            column: :id,
            type: :bigint,
            with: [channel_id: :channel_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :position, :smallint, primary_key: true
      add :author_id, :bigint, null: false
      add :guild_id, :bigint
      add :namespace, :text, null: false
      add :blake3, :blake3, null: false
      add :name, :text, null: false
      add :size, :bigint, null: false
      add :mime, :text, null: false, default: ""
      add :width, :integer, null: false, default: 0
      add :height, :integer, null: false, default: 0
      # Превью файла в Kitsunebi; нет — NULL.
      add :thumbnail, :blake3
      add :thumbhash, :text, null: false, default: ""
      add :spoiler, :boolean, null: false, default: false
      add :description, :text, null: false, default: ""
    end

    create table(:file_releases) do
      add :namespace, :text, null: false
      add :blake3, :blake3, null: false
      timestamps(updated_at: false, type: :timestamptz)
    end
  end
end
