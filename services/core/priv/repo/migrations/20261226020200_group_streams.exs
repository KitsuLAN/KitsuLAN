defmodule Kitsulan.Repo.Migrations.GroupStreams do
  use Ecto.Migration

  def up do
    execute("""
    INSERT INTO channels(id,kind,inserted_at)
      SELECT id,2,now() FROM direct_groups
    ON CONFLICT (id) DO NOTHING
    """)
  end

  # Откат приложения не должен удалять переписку.
  def down, do: :ok
end
