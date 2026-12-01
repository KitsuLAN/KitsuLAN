defmodule Kitsulan.Repo.Migrations.InstanceInviteRevoked do
  use Ecto.Migration

  # Приглашение на инстанс можно отозвать (Р298): отозванное не тратится, в списке — «отозвано».
  def change do
    alter table(:instance_invites) do
      add :revoked_at, :utc_datetime_usec
    end
  end
end
