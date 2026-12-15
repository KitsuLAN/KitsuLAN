defmodule Kitsulan.Repo.Migrations.ProfileDetails do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :accent_color, :integer
      add :timezone, :text
      add :timezone_privacy_flags, :integer, null: false, default: 1
    end

    create constraint(:users, :profile_color_range, check: "accent_color BETWEEN 0 AND 16777215")

    create constraint(:users, :profile_timezone_flags,
             check: "timezone_privacy_flags BETWEEN 0 AND 7"
           )
  end
end
