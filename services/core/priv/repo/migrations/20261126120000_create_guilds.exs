defmodule Kitsulan.Repo.Migrations.CreateGuilds do
  use Ecto.Migration

  # Ш3: гильдии, каналы, роли, участники, инвайты, баны (контракт — guild.v1).
  # Писатель у гильдии один — её процесс (Kitsulan.Guilds.Server).
  def change do
    create table(:guilds, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :name, :text, null: false
      add :description, :text, null: false, default: ""
      add :icon_blake3, :binary
      add :owner_id, references(:users, type: :bigint, on_delete: :restrict), null: false
      timestamps(type: :utc_datetime_usec)
    end

    # У @everyone role_id == guild_id.
    create table(:roles, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :color, :integer, null: false, default: 0
      add :position, :integer, null: false, default: 0
      # Маска guild.v1.Permission; бит N — значение N.
      add :permissions, :bigint, null: false, default: 0
      add :hoist, :boolean, null: false, default: false
      add :mentionable, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:roles, [:guild_id])

    create table(:channels, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :parent_id, references(:channels, type: :bigint, on_delete: :nilify_all)
      # guild.v1.ChannelKind
      add :kind, :smallint, null: false
      add :name, :text, null: false
      add :topic, :text, null: false, default: ""
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:channels, [:guild_id])

    create table(:permission_overwrites, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      # guild.v1.OverwriteTarget
      add :target, :smallint, null: false, primary_key: true
      add :target_id, :bigint, null: false, primary_key: true
      add :allow, :bigint, null: false, default: 0
      add :deny, :bigint, null: false, default: 0
    end

    create table(:members, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :nickname, :text, null: false, default: ""
      add :joined_at, :utc_datetime_usec, null: false
    end

    # «Мои гильдии» для Ready.
    create index(:members, [:user_id])

    create table(:member_roles, primary_key: false) do
      add :guild_id, :bigint, null: false, primary_key: true

      add :user_id,
          references(:members,
            column: :user_id,
            type: :bigint,
            with: [guild_id: :guild_id],
            on_delete: :delete_all
          ),
          null: false,
          primary_key: true

      add :role_id, references(:roles, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true
    end

    # Код инвайта гильдии хранится открыто: им и делятся.
    create table(:guild_invites, primary_key: false) do
      add :code, :text, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :channel_id, references(:channels, type: :bigint, on_delete: :nilify_all)
      add :inviter_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :expires_at, :utc_datetime_usec
      add :max_uses, :integer, null: false, default: 0
      add :uses, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:guild_invites, [:guild_id])

    create table(:bans, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :reason, :text, null: false, default: ""
      add :banned_by_id, references(:users, type: :bigint, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end
end
