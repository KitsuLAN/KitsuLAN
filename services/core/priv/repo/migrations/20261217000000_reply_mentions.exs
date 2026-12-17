defmodule Kitsulan.Repo.Migrations.ReplyMentions do
  use Ecto.Migration

  def change do
    for name <- [:users, :members] do
      alter table(name) do
        add :mention_flags, :smallint, null: false, default: 0
      end

      create constraint(name, :"#{name}_mention_flags", check: "mention_flags IN (0, 1, 2, 5, 6)")
    end
  end
end
