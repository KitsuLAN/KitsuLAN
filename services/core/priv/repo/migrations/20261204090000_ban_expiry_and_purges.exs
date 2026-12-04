defmodule Kitsulan.Repo.Migrations.BanExpiryAndPurges do
  use Ecto.Migration

  # Паритет 2.2 (Р362): бан на срок — `bans.expires_at` (NULL — бессрочный); удаление сообщений при бане —
  # очередь `message_purges`: сообщения автора в каналах и ветках сообщества, записанные с момента `since`; её
  # разбирает лидер кластера (`Kitsulan.Messages.Purges`).
  #
  # Совместимо с прежним кодом (Р354): новая колонка с NULL и новая таблица.
  def up do
    execute "ALTER TABLE bans ADD COLUMN expires_at timestamptz"
    execute "CREATE INDEX bans_expires_at ON bans (expires_at) WHERE expires_at IS NOT NULL"

    execute """
    CREATE TABLE message_purges (
      id bigserial PRIMARY KEY,
      guild_id bigint NOT NULL REFERENCES guilds (id) ON DELETE CASCADE,
      author_id bigint NOT NULL REFERENCES users (id) ON DELETE CASCADE,
      since timestamptz NOT NULL,
      inserted_at timestamptz NOT NULL DEFAULT now()
    )
    """

    execute "SELECT grant_app_role()"
  end

  def down do
    execute "DROP TABLE message_purges"
    execute "DROP INDEX bans_expires_at"
    execute "ALTER TABLE bans DROP COLUMN expires_at"
  end
end
