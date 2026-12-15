defmodule Kitsulan.Repo.Migrations.DeveloperApplications do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      add :allow_user_applications, :boolean, null: false, default: false
    end

    create table(:developer_applications, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
    end

    create index(:developer_applications, [:user_id, :id])
  end
end
