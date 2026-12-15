defmodule Kitsulan.Repo.Migrations.BroadcastChannels do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind, ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 10)"
  end

  def down do
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind, ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 9)"
    execute "UPDATE roles SET permissions = permissions & ~(3::bigint << 40)"
  end
end
