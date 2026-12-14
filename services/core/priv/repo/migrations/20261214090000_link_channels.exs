defmodule Kitsulan.Repo.Migrations.LinkChannels do
  use Ecto.Migration

  def up do
    execute """
    ALTER TABLE guild_channels
      DROP CONSTRAINT kind,
      ADD COLUMN url text,
      ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 8),
      ADD CONSTRAINT link_url CHECK (
        (kind = 8) = (url IS NOT NULL) AND
        (url IS NULL OR char_length(url) BETWEEN 1 AND 2048)
      )
    """
  end

  def down do
    execute """
    ALTER TABLE guild_channels
      DROP CONSTRAINT link_url,
      DROP CONSTRAINT kind,
      ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 7),
      DROP COLUMN url
    """
  end
end
