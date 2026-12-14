defmodule Kitsulan.Repo.Migrations.MemberJoinSource do
  use Ecto.Migration

  def change do
    alter table(:members) do
      add :join_source, :string
      add :source_invite_code, :string
      add :inviter_id, :bigint
    end
  end
end
