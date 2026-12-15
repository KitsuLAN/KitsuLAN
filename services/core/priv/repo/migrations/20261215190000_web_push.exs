defmodule Kitsulan.Repo.Migrations.WebPush do
  use Ecto.Migration

  def up do
    create table(:web_push_subscriptions, primary_key: false) do
      add :device_id, references(:devices, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :fingerprint, :binary, null: false
      add :sealed, :binary, null: false
      add :preview, :boolean, null: false, default: false
    end

    create unique_index(:web_push_subscriptions, [:fingerprint])

    create table(:web_push_jobs, primary_key: false) do
      add :device_id,
          references(:web_push_subscriptions,
            column: :device_id,
            type: :bigint,
            on_delete: :delete_all
          ),
          primary_key: true

      add :channel_id, :bigint, primary_key: true
      add :guild_id, :bigint
      add :message_id, :bigint, null: false
      add :attempts, :integer, null: false, default: 0
      add :due, :utc_datetime_usec, null: false
      add :expires, :utc_datetime_usec, null: false
    end

    create index(:web_push_jobs, [:due])

    execute """
    CREATE FUNCTION drop_web_push() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      DELETE FROM web_push_subscriptions WHERE device_id=NEW.id;
      RETURN NEW;
    END $$;
    """

    execute """
    CREATE TRIGGER drop_web_push AFTER UPDATE OF revoked_at ON devices
    FOR EACH ROW WHEN (NEW.revoked_at IS NOT NULL) EXECUTE FUNCTION drop_web_push()
    """
  end

  def down do
    execute "DROP TRIGGER drop_web_push ON devices"
    execute "DROP FUNCTION drop_web_push()"
    drop table(:web_push_jobs)
    drop table(:web_push_subscriptions)
  end
end
