defmodule Kitsulan.Repo.Migrations.GuildVanityCode do
  use Ecto.Migration

  # Свой адрес сообщества (паритет 2.3, Р364): постоянный инвайт с кодом, который выбрало сообщество, — строка
  # `guild_invites` с `vanity`, как у Fluxer. Код один на инстанс — по первичному ключу инвайтов; у сообщества —
  # не больше одного адреса. `guilds.vanity_code` — тот же код для снимка сообщества.
  #
  # Совместимо с прежним кодом (Р354): колонки с умолчанием; прежний код адресов не создаёт.
  def up do
    execute "ALTER TABLE guilds ADD COLUMN vanity_code text"
    execute "ALTER TABLE guild_invites ADD COLUMN vanity boolean NOT NULL DEFAULT false"

    execute "CREATE UNIQUE INDEX guild_invites_vanity_guild ON guild_invites (guild_id) WHERE vanity"
  end

  def down do
    execute "DROP INDEX guild_invites_vanity_guild"
    execute "ALTER TABLE guild_invites DROP COLUMN vanity"
    execute "ALTER TABLE guilds DROP COLUMN vanity_code"
  end
end
