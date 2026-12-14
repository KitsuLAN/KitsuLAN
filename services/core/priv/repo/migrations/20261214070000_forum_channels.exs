defmodule Kitsulan.Repo.Migrations.ForumChannels do
  use Ecto.Migration

  def up do
    execute """
    ALTER TABLE guild_channels
      DROP CONSTRAINT kind,
      ADD COLUMN forum jsonb,
      ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 7),
      ADD CONSTRAINT forum_settings CHECK (
        (kind IN (6, 7)) = (forum IS NOT NULL) AND
        (forum IS NULL OR jsonb_typeof(forum) = 'object')
      )
    """
  end

  # Если форумы уже созданы, проверка остановит откат без потери настроек.
  def down do
    execute """
    ALTER TABLE guild_channels
      DROP CONSTRAINT forum_settings,
      DROP CONSTRAINT kind,
      ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 5),
      DROP COLUMN forum
    """
  end
end
