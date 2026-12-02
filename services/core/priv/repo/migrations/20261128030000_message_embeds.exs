defmodule Kitsulan.Repo.Migrations.MessageEmbeds do
  use Ecto.Migration

  # Превью ссылок (Ш6в): карточки от Kitsunebi с картинкой — файлом неймспейса сообщения
  # (ссылка на неё снимается, как у вложений), и «превью убраны» (Р226). Список — один `jsonb`
  # (Р311): читается и пишется целиком.
  def change do
    alter table(:messages) do
      add :embeds, :map, null: false, default: fragment("'[]'::jsonb")
      add :embeds_suppressed, :boolean, null: false, default: false
    end
  end
end
