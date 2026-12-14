defmodule Kitsulan.Repo.Migrations.MyMessagePurges do
  use Ecto.Migration

  def up do
    create index(:messages, [:author_id, :channel_id, :id])

    execute """
    CREATE TABLE my_message_purges (
      id bigserial PRIMARY KEY,
      author_id bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      channel_id bigint NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
      guild_id bigint REFERENCES guilds(id) ON DELETE CASCADE,
      retry_at timestamptz NOT NULL DEFAULT now(),
      message_ids bigint[] NOT NULL CHECK (cardinality(message_ids) BETWEEN 1 AND 100)
    )
    """

    execute "SELECT grant_app_role()"
  end

  def down do
    execute "DROP TABLE my_message_purges"
    drop index(:messages, [:author_id, :channel_id, :id])
  end
end
