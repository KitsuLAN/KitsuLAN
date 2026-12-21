defmodule Kitsulan.Repo.Migrations.SwarmEpochs do
  use Ecto.Migration

  def up do
    create index(:message_attachments, [:channel_id, :blake3])
    create index(:message_torrents, [:channel_id, :swarm])

    execute """
    CREATE TABLE swarm_epochs (
      namespace text NOT NULL, user_id bigint NOT NULL, epoch bigint NOT NULL,
      pending boolean NOT NULL DEFAULT true, attempted_at timestamptz,
      PRIMARY KEY(namespace,user_id)
    )
    """

    execute "CREATE INDEX swarm_pending ON swarm_epochs (attempted_at NULLS FIRST) WHERE pending"

    execute """
    CREATE FUNCTION revoke_member_swarm() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      UPDATE swarm_epochs SET epoch=epoch+1, pending=true, attempted_at=NULL
      WHERE namespace='kitsulan:guild:' || OLD.guild_id AND user_id=OLD.user_id;
      RETURN OLD;
    END
    $$
    """

    execute """
    CREATE TRIGGER revoke_member_swarm AFTER DELETE ON members
      FOR EACH ROW EXECUTE FUNCTION revoke_member_swarm()
    """
  end

  def down do
    drop_if_exists index(:message_torrents, [:channel_id, :swarm])
    drop_if_exists index(:message_attachments, [:channel_id, :blake3])
    execute "DROP TRIGGER revoke_member_swarm ON members"
    execute "DROP FUNCTION revoke_member_swarm()"
    execute "DROP TABLE swarm_epochs"
  end
end
