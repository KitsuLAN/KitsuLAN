defmodule Kitsulan.Repo.Migrations.GuildHeirs do
  use Ecto.Migration

  # Наследники сообщества (Р288): очередь и срок отсутствия владельца; когда человек был последний
  # раз — для передачи за отсутствие (устройства уходят по сроку, а память о входе нужна дольше).
  def change do
    alter table(:guilds) do
      add :heir_ids, {:array, :bigint}, null: false, default: []
      add :inherit_after_days, :smallint, null: false, default: 90
    end

    alter table(:users) do
      add :last_active_at, :utc_datetime_usec
    end

    execute(
      """
      UPDATE users u SET last_active_at = COALESCE(
        (SELECT max(d.last_seen_at) FROM devices d WHERE d.user_id = u.id), u.inserted_at)
      """,
      ""
    )
  end
end
