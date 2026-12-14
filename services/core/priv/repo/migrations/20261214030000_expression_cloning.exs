defmodule Kitsulan.Repo.Migrations.ExpressionCloning do
  use Ecto.Migration

  def change do
    alter table(:guilds) do
      add :allow_emoji_cloning, :boolean, null: false, default: false
      add :allow_sticker_cloning, :boolean, null: false, default: false
    end
  end
end
