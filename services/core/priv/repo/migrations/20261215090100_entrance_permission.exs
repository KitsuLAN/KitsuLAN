defmodule Kitsulan.Repo.Migrations.EntrancePermission do
  use Ecto.Migration
  @bit 137_438_953_472
  def up, do: execute("UPDATE roles SET permissions = permissions | #{@bit} WHERE id = guild_id")

  def down,
    do:
      execute(
        "UPDATE roles SET permissions = permissions & ~#{@bit} WHERE permissions & #{@bit} <> 0"
      )
end
