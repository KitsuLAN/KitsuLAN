defmodule Kitsulan.Repo.Migrations.ForumUnread do
  use Ecto.Migration

  def change do
    alter table(:notification_settings) do
      add :hide_new_posts, :boolean, null: false, default: false
    end
  end
end
