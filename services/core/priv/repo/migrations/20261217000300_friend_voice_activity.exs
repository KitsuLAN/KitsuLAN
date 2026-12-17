defmodule Kitsulan.Repo.Migrations.FriendVoiceActivity do
  use Ecto.Migration

  def change do
    alter table(:friendships) do
      add :low_voice, :boolean
      add :high_voice, :boolean
    end
  end
end
