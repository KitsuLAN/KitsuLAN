defmodule Kitsulan.Repo.Migrations.InstanceBadges do
  use Ecto.Migration

  def change do
    create table(:instance_badges, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :name, :text, null: false
      add :description, :text, null: false
      add :image_key, :text, null: false
      add :mime, :text, null: false
      add :image, :binary, null: false
    end

    create index(:instance_badges, [:image_key])

    create constraint(:instance_badges, :badge_image,
             check:
               "mime IN ('image/png','image/webp') AND octet_length(image) BETWEEN 1 AND 262144"
           )

    create table(:instance_badge_grants, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true

      add :badge_id, references(:instance_badges, type: :bigint, on_delete: :delete_all),
        primary_key: true
    end

    create index(:instance_badge_grants, [:badge_id])

    create table(:instance_badge_roles, primary_key: false) do
      add :role_id, references(:roles, type: :bigint, on_delete: :delete_all), primary_key: true

      add :badge_id, references(:instance_badges, type: :bigint, on_delete: :delete_all),
        primary_key: true
    end

    create index(:instance_badge_roles, [:badge_id])

    alter table(:users) do
      add :hidden_instance_badges, {:array, :bigint}, null: false, default: []
    end
  end
end
