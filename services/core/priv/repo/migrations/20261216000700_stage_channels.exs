defmodule Kitsulan.Repo.Migrations.StageChannels do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind, ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 9)"
    execute "UPDATE roles SET permissions = permissions | (1::bigint << 38) WHERE id = guild_id"
  end

  def down do
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind, ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 8)"
    execute "UPDATE roles SET permissions = permissions & ~(3::bigint << 38)"
  end
end
