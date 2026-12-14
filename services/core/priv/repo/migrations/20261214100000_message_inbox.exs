defmodule Kitsulan.Repo.Migrations.MessageInbox do
  use Ecto.Migration

  def up do
    alter table(:instance_settings) do
      add :max_bookmarks, :integer, null: false, default: 300
    end

    create constraint(:instance_settings, :bookmark_range,
             check: "max_bookmarks BETWEEN 1 AND 10000"
           )

    for name <- [:message_bookmarks, :recent_mentions] do
      create table(name, primary_key: false) do
        add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
        add :message_id, :bigint, primary_key: true
        add :channel_id, :bigint, null: false

        if name == :recent_mentions do
          add :guild_id, :bigint, null: false
          add :everyone, :boolean, null: false
          add :roles, :boolean, null: false
          add :delivered_at, :utc_datetime_usec, null: false
        end
      end

      create index(name, [:channel_id, :message_id])

      execute "ALTER TABLE #{name} ADD CONSTRAINT #{name}_message FOREIGN KEY (channel_id, message_id) REFERENCES messages (channel_id, id) ON DELETE CASCADE"
    end

    create index(:recent_mentions, [:delivered_at])
  end

  def down do
    drop table(:recent_mentions)
    drop table(:message_bookmarks)

    alter table(:instance_settings) do
      remove :max_bookmarks
    end
  end
end
