defmodule Kitsulan.Repo.Migrations.MessageAttachments do
  use Ecto.Migration

  # Вложения сообщения (Ш6а): сведения о файлах в Kitsunebi, вместе с неймспейсом —
  # по нему снимается ссылка, когда сообщение удаляют. И очередь снятия ссылок:
  # строка пишется в той же транзакции, что удаление, и доносится до Kitsunebi
  # фоном с повторами.
  def change do
    alter table(:messages) do
      add :attachments, {:array, :map}, null: false, default: []
    end

    create table(:file_releases) do
      add :namespace, :text, null: false
      add :blake3, :binary, null: false
      timestamps(updated_at: false, type: :utc_datetime_usec)
    end
  end
end
