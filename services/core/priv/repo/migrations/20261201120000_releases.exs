defmodule Kitsulan.Repo.Migrations.Releases do
  use Ecto.Migration

  # Релизы (Р307, разбор «В»): публичные файлы сообщества. Выключатель инстанса — по умолчанию
  # выключен; у сообщения-версии — что опубликовано; релиз — последний номер указателя, его манифест
  # (снят — нет) и сообщение последней версии; файлы версий — по ним снимаются закрепы и ссылки и
  # считается квота сообщества.
  def change do
    alter table(:instance_settings) do
      add :public_files, :boolean, null: false, default: false
    end

    alter table(:messages) do
      add :release, :map
    end

    create table(:releases, primary_key: false) do
      add :guild_id, :bigint, null: false, primary_key: true
      add :name, :text, null: false, primary_key: true
      add :channel_id, :bigint, null: false
      add :seq, :bigint, null: false
      add :manifest, :binary
      add :message_id, :bigint
      add :withdrawn_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create table(:release_files, primary_key: false) do
      add :guild_id, :bigint, null: false, primary_key: true
      add :name, :text, null: false, primary_key: true
      add :seq, :bigint, null: false, primary_key: true
      add :blake3, :blake3, null: false, primary_key: true
      add :size, :bigint, null: false
    end
  end
end
