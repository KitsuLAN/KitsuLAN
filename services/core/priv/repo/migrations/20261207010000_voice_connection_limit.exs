defmodule Kitsulan.Repo.Migrations.VoiceConnectionLimit do
  use Ecto.Migration

  # Несколько устройств одного человека в голосовом канале (Р369, паритет 6.1): сколько его
  # подключений может быть в канале сразу — 1–100, по умолчанию 5, как у Fluxer.
  def change do
    alter table(:guild_channels) do
      add :voice_connection_limit, :integer, null: false, default: 5
    end
  end
end
