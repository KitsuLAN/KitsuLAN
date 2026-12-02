defmodule Kitsulan.Repo.Migrations.ChannelE2ee do
  use Ecto.Migration

  # Сквозное шифрование звонка голосового канала (Ш7д, Р326): флаг ставит тот, у кого есть
  # `manage_channels`; смена заканчивает идущий звонок. Звонки в личных шифруются всегда — у
  # личного канала флага нет.
  def change do
    alter table(:guild_channels) do
      add :e2ee, :boolean, null: false, default: false
    end
  end
end
