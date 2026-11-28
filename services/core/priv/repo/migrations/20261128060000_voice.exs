defmodule Kitsulan.Repo.Migrations.Voice do
  use Ecto.Migration

  # Голос (Ш7): предел и битрейт голосового канала (Р261), заглушение и оглушение модератором
  # (Р256). У @everyone уже созданных сообществ — новые права по умолчанию (Р256): камера,
  # показ экрана и голосовая активность (биты guild.v1.Permission 22, 23, 24).
  def change do
    alter table(:guild_channels) do
      add :user_limit, :integer, null: false, default: 0
      add :bitrate, :integer, null: false, default: 0
    end

    alter table(:members) do
      add :voice_mute, :boolean, null: false, default: false
      add :voice_deaf, :boolean, null: false, default: false
    end

    execute(
      "UPDATE roles SET permissions = permissions | #{Bitwise.bsl(1, 22) + Bitwise.bsl(1, 23) + Bitwise.bsl(1, 24)} WHERE id = guild_id",
      ""
    )
  end
end
