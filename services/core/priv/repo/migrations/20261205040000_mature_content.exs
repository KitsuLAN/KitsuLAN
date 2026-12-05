defmodule Kitsulan.Repo.Migrations.MatureContent do
  use Ecto.Migration

  # 18+ у всего сообщества и предупреждение о содержимом (паритет 2.3, Р364, `Kitsulan.Guilds.Mature`): канал 18+,
  # если отмечен сам или всё сообщество; предупреждение — у сообщества и у канала, текст до 200 символов (пусто —
  # обычный текст клиента).
  #
  # Совместимо с прежним кодом (Р354): колонки с умолчаниями «выключено».
  def up do
    execute """
    ALTER TABLE guilds
      ADD COLUMN nsfw boolean NOT NULL DEFAULT false,
      ADD COLUMN content_warning boolean NOT NULL DEFAULT false,
      ADD COLUMN content_warning_text text NOT NULL DEFAULT ''
        CONSTRAINT content_warning_text CHECK (char_length(content_warning_text) <= 200)
    """

    execute """
    ALTER TABLE guild_channels
      ADD COLUMN content_warning boolean NOT NULL DEFAULT false,
      ADD COLUMN content_warning_text text NOT NULL DEFAULT ''
        CONSTRAINT content_warning_text CHECK (char_length(content_warning_text) <= 200)
    """
  end

  def down do
    execute "ALTER TABLE guild_channels DROP COLUMN content_warning, DROP COLUMN content_warning_text"

    execute "ALTER TABLE guilds DROP COLUMN nsfw, DROP COLUMN content_warning, DROP COLUMN content_warning_text"
  end
end
