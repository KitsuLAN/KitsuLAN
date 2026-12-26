defmodule Kitsulan.Repo.Migrations.UnreadBadges do
  use Ecto.Migration

  def up do
    alter table(:notification_settings) do
      add :unread_badges, :smallint, null: false, default: 0
    end

    create constraint(:notification_settings, :unread_badges_level,
             check: "unread_badges BETWEEN 0 AND 3"
           )

    execute "UPDATE notification_settings SET unread_badges = 2 WHERE hide_unread_badge"
  end

  def down do
    drop constraint(:notification_settings, :unread_badges_level)

    alter table(:notification_settings) do
      remove :unread_badges
    end
  end
end
