defmodule Kitsulan.Repo.Migrations.ShortLinks do
  use Ecto.Migration

  # Короткие ссылки (Р337, Р340): `/s/<код>` — на свой адрес инстанса (путь) или на чужой сайт
  # (адрес), если администратор включил чужие (`external_short_links`, по умолчанию выключено). Код —
  # 8 знаков без похожих, открытый: это адрес, не секрет. Та же цель того же человека — та же ссылка
  # (уникальность по автору и цели). Срок: свои — без срока, чужие — 30 дней; просроченные убирает
  # уборка. Учётная запись уходит — уходят и её ссылки. Права рабочей роли (Р314) — по умолчанию.
  def change do
    create table(:short_links, primary_key: false) do
      add :code, :text, primary_key: true
      add :author_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :external, :boolean, null: false
      add :target, :text, null: false
      add :expires_at, :timestamptz
      timestamps(type: :timestamptz, updated_at: false)
    end

    create constraint(:short_links, :target_kind,
             check: "(external AND target ~ '^https?://') OR (NOT external AND target ~ '^/')"
           )

    create unique_index(:short_links, [:author_id, :target])
    create index(:short_links, [:expires_at], where: "expires_at IS NOT NULL")
    create index(:short_links, [:inserted_at])

    alter table(:instance_settings) do
      add :external_short_links, :boolean, null: false, default: false
    end
  end
end
