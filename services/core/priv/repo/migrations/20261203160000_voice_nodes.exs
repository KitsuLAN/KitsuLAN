defmodule Kitsulan.Repo.Migrations.VoiceNodes do
  use Ecto.Migration

  # Голосовые узлы (Р341): LiveKit на серверах друзей, их добавляет администратор в панели. Узел
  # инстанса из Compose («Основной», id 1) здесь не хранится — он из окружения ядра. Ключ LiveKit —
  # открытым текстом, как секреты TOTP: им подписываются токены и вебхуки этого узла. `api_url` —
  # адрес Server API для ядра, если он не совпадает с адресом для клиентов (узел в той же сети).
  # «Только зашифрованные звонки» у нового узла включено. Права рабочей роли (Р314) — по умолчанию.
  #
  # Узел голосового канала (`voice_node_id`, 0 — «Автоматически») — без внешнего ключа: «Основного»
  # в таблице нет, а удалённый узел ядро читает как «Автоматически».
  def change do
    create table(:voice_nodes, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :name, :text, null: false
      add :emoji, :text, null: false, default: ""
      add :url, :text, null: false
      add :api_url, :text, null: false, default: ""
      add :api_key, :text, null: false
      add :api_secret, :text, null: false
      add :e2ee_only, :boolean, null: false, default: true
      add :enabled, :boolean, null: false, default: true
      timestamps(type: :timestamptz)
    end

    create unique_index(:voice_nodes, [:api_key])
    create unique_index(:voice_nodes, [:url])

    alter table(:guild_channels) do
      add :voice_node_id, :bigint, null: false, default: 0
    end
  end
end
