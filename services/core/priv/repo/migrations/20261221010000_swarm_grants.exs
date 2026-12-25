defmodule Kitsulan.Repo.Migrations.SwarmGrants do
  use Ecto.Migration

  def up do
    create index(:message_attachments, [:namespace, :blake3, :channel_id])
    create index(:message_torrents, [:namespace, :swarm, :channel_id])

    execute """
    CREATE TABLE swarm_grants (
      namespace text NOT NULL, user_id bigint NOT NULL, resource text COLLATE "C" NOT NULL,
      epoch bigint NOT NULL, serial bigint NOT NULL DEFAULT 1, seq bigint NOT NULL DEFAULT 1,
      active boolean NOT NULL DEFAULT true, blocked boolean NOT NULL DEFAULT false,
      expires bigint NOT NULL, pending boolean NOT NULL DEFAULT false,
      attempted_at timestamptz, checked_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY(namespace,user_id,resource)
    )
    """

    execute "CREATE INDEX swarm_grants_check ON swarm_grants(checked_at) WHERE active"

    execute "CREATE INDEX swarm_grants_send ON swarm_grants(attempted_at NULLS FIRST) WHERE pending"

    execute """
    CREATE FUNCTION clear_swarm_grants() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      DELETE FROM swarm_grants WHERE namespace=NEW.namespace AND user_id=NEW.user_id AND epoch<NEW.epoch;
      RETURN NEW;
    END
    $$
    """

    execute """
    CREATE TRIGGER clear_swarm_grants AFTER UPDATE OF epoch ON swarm_epochs
      FOR EACH ROW EXECUTE FUNCTION clear_swarm_grants()
    """
  end

  def down do
    execute "DROP TRIGGER clear_swarm_grants ON swarm_epochs"
    execute "DROP FUNCTION clear_swarm_grants()"
    execute "DROP TABLE swarm_grants"
    drop index(:message_attachments, [:namespace, :blake3, :channel_id])
    drop index(:message_torrents, [:namespace, :swarm, :channel_id])
  end
end
