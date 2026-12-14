defmodule Kitsulan.Repo.Migrations.TemplateContentFilter do
  use Ecto.Migration

  def change do
    alter table(:guilds) do
      add :explicit_content_filter, :integer, null: false, default: 0
    end
  end
end
