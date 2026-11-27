defmodule Kitsulan.Repo.Migrations.StreamVersions do
  use Ecto.Migration

  # Версии потоков (Ш5.3б, Р86, Р87).
  def change do
    # Голова потока аккаунта: версию двигает каждое изменение его строк, под
    # блокировкой этой строки (`Kitsulan.Account.bump!/1`).
    create table(:account_states, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :version, :bigint, null: false, default: 0
    end

    # Строки потока аккаунта: версия их последнего изменения. `Sync` отдаёт
    # строки с версией больше присланной.
    for table <- [:users, :user_settings, :notification_settings, :blocks, :members] do
      alter table(table) do
        add :version, :bigint, null: false, default: 0
      end
    end

    alter table(:direct_participants) do
      add :version, :bigint, null: false, default: 0
    end

    # Версия структуры сообщества: сообщество, каналы, роли, права каналов.
    alter table(:guilds) do
      add :version, :bigint, null: false, default: 0
    end
  end
end
