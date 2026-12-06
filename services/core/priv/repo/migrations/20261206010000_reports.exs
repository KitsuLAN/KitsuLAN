defmodule Kitsulan.Repo.Migrations.Reports do
  use Ecto.Migration

  # Жалобы администраторам инстанса (паритет 2.4, Р365): на сообщение, человека или сообщество, со
  # снимком доказательств (`evidence`) и ссылками на файлы снимка (`files`) — их жалоба держит в
  # Kitsunebi, пока хранится, и отпускает через очередь `file_releases`, когда её удаляют.
  #
  # Нерешённая — `resolved_at` пуст; решённая — с итогом (`resolution`: 1 — меры приняты, 2 — нарушения
  # нет, 3 — дубликат) и кем решена. Заметки администраторов — `report_notes`, только добавляются.
  # Пределы частоты (как у Fluxer: за час) и повторы считаются по самой таблице — отсюда индексы по
  # пожаловавшемуся и по сообщению.
  #
  # Настройки инстанса: срок хранения решённых жалоб (по умолчанию 365 дней) и адрес правил инстанса —
  # ссылка в формах жалоб (пусто — без ссылки).
  #
  # Совместимо с прежним кодом (Р354): новые таблицы и колонки с умолчаниями.
  def change do
    create table(:reports, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :target, :smallint, null: false
      add :reporter_id, references(:users, type: :bigint, on_delete: :nothing), null: false
      add :reported_user_id, :bigint
      add :guild_id, :bigint
      add :channel_id, :bigint
      add :message_id, :bigint
      add :invite_code, :text
      add :reason, :text, null: false
      add :urgent, :boolean, null: false
      add :revision_hash, :text, null: false
      add :locale, :text, null: false
      add :steps, :jsonb, null: false
      add :evidence, :jsonb, null: false
      add :files, :jsonb, null: false, default: "[]"
      add :resolution, :smallint
      add :resolved_by_id, :bigint
      add :resolved_at, :timestamptz
      timestamps(type: :timestamptz, updated_at: false)
    end

    create constraint(:reports, :target_kind, check: "target IN (1, 2, 3)")

    create constraint(:reports, :resolved,
             check:
               "(resolved_at IS NULL AND resolution IS NULL) OR " <>
                 "(resolved_at IS NOT NULL AND resolution IN (1, 2, 3))"
           )

    # Очередь панели: нерешённые, срочные первыми.
    create index(:reports, ["urgent DESC", :id],
             name: :reports_pending_index,
             where: "resolved_at IS NULL"
           )

    create index(:reports, [:reporter_id, :inserted_at])
    create index(:reports, [:message_id, :inserted_at], where: "message_id IS NOT NULL")
    create index(:reports, [:reported_user_id], where: "reported_user_id IS NOT NULL")
    create index(:reports, [:guild_id], where: "guild_id IS NOT NULL")
    create index(:reports, [:resolved_at], where: "resolved_at IS NOT NULL")

    create table(:report_notes, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :report_id, references(:reports, type: :bigint, on_delete: :delete_all), null: false
      add :author_id, :bigint, null: false
      add :body, :text, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:report_notes, [:report_id, :id])

    alter table(:instance_settings) do
      add :report_retention_days, :integer, null: false, default: 365
      add :rules_url, :text, null: false, default: ""
    end
  end
end
