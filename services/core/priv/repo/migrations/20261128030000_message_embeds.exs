defmodule Kitsulan.Repo.Migrations.MessageEmbeds do
  use Ecto.Migration

  # Превью ссылок (Ш6в): карточки от Kitsunebi с картинкой — файлом неймспейса сообщения
  # (ссылка на неё снимается, как у вложений), и «превью убраны» (Р226).
  def change do
    alter table(:messages) do
      add :embeds, {:array, :map}, null: false, default: []
      add :embeds_suppressed, :boolean, null: false, default: false
    end
  end
end
