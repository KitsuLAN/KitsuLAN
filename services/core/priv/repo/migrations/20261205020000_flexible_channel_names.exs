defmodule Kitsulan.Repo.Migrations.FlexibleChannelNames do
  use Ecto.Migration

  # Правила имён каналов (паритет 2.3, Р364): «гибкие имена» сообщества. Выключены — имена текстовых и новостных
  # каналов приводятся к виду Fluxer (`Kitsulan.Guilds.ChannelNames`). У прежних сообществ имена остаются как
  # есть — флажок включён; новые сообщества ядро создаёт с выключенным, как Fluxer.
  #
  # Совместимо с прежним кодом (Р354): колонка с умолчанием; прежний код имён не правит — и его сообщества
  # получают включённый флажок.
  def up do
    execute "ALTER TABLE guilds ADD COLUMN flexible_channel_names boolean NOT NULL DEFAULT true"
  end

  def down do
    execute "ALTER TABLE guilds DROP COLUMN flexible_channel_names"
  end
end
