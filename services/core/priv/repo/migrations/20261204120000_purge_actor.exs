defmodule Kitsulan.Repo.Migrations.PurgeActor do
  use Ecto.Migration

  # Удаление сообщений при бане (Р362) запоминает, кто забанил: массовое удаление — в журнал действий от его имени
  # (Р363).
  #
  # Совместимо с прежним кодом (Р354): новая колонка с NULL.
  def up do
    execute "ALTER TABLE message_purges ADD COLUMN actor_id bigint REFERENCES users (id) ON DELETE SET NULL"
  end

  def down do
    execute "ALTER TABLE message_purges DROP COLUMN actor_id"
  end
end
