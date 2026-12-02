defmodule Kitsulan.Repo.Migrations.Messages do
  use Ecto.Migration

  # Сообщения и поток канала (Р19, Р83, Р91; Ш5.3а). Ключи — под разбиение по
  # каналу: сообщение и его дети несут `channel_id` (Р91), хотя разбиения нет.
  def change do
    # Реакция и закреп переписывают строку: запас места на странице даёт
    # Postgres обновить её на месте, не трогая индексы (REVIEW_db.md § 2.3).
    create table(:messages, primary_key: false, options: "WITH (fillfactor = 90)") do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      # Snowflake; внутри канала строго растёт — его выдаёт голова потока.
      add :id, :bigint, primary_key: true
      add :author_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :content, :text, null: false
      add :edited_at, :timestamptz

      # Время действия последней применённой правки (офлайн-действия, Р23); пусто — правок не было.
      add :edit_issued_at, :timestamptz
      add :reply_to_id, :bigint

      # Кого упомянули — строками `message_user_mentions` и `message_role_mentions` (Р311).
      add :mention_everyone, :boolean, null: false, default: false

      # Ключ идемпотентности автора; 0 — не задан (до таблицы мутаций, Р89).
      add :nonce, :bigint, null: false, default: 0
      # Изменение канала, которым сообщение появилось.
      add :created_pts, :bigint, null: false

      # Сводка реакций — `message_reaction_counts` (Р311): строка сообщения от реакций не меняется.
      add :pinned_at, :timestamptz
      timestamps(type: :timestamptz, updated_at: false)
    end

    create unique_index(:messages, [:author_id, :nonce],
             where: "nonce <> 0",
             name: :messages_author_nonce
           )

    create index(:messages, [:channel_id, :pinned_at],
             where: "pinned_at IS NOT NULL",
             name: :messages_pinned
           )

    create table(:message_reactions, primary_key: false) do
      add :channel_id, :bigint, primary_key: true

      add :message_id,
          references(:messages,
            column: :id,
            type: :bigint,
            with: [channel_id: :channel_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :emoji, :text, primary_key: true
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:message_reactions, [:user_id])

    # Упоминания (Р311): строками, а не массивами в строке сообщения. Индекс по человеку — «входящие
    # упоминания» и счёт непрочитанных упоминаний без перебора сообщений.
    for {table, target} <- [message_user_mentions: :user_id, message_role_mentions: :role_id] do
      create table(table, primary_key: false) do
        add :channel_id, :bigint, primary_key: true

        add :message_id,
            references(:messages,
              column: :id,
              type: :bigint,
              with: [channel_id: :channel_id],
              on_delete: :delete_all
            ),
            primary_key: true

        add target, :bigint, primary_key: true
      end
    end

    create index(:message_user_mentions, [:user_id, :channel_id, :message_id])

    # Сводка реакций (Р75, Р311): эмодзи, сколько и когда появилось — для порядка. Ведёт её триггер по
    # `message_reactions`: производное — в базе, при любом пути записи (Р312).
    create table(:message_reaction_counts, primary_key: false) do
      add :channel_id, :bigint, primary_key: true

      add :message_id,
          references(:messages,
            column: :id,
            type: :bigint,
            with: [channel_id: :channel_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :emoji, :text, primary_key: true
      add :count, :integer, null: false
      add :first_at, :timestamptz, null: false
    end

    create constraint(:message_reaction_counts, :count, check: "count > 0")

    execute(
      """
      CREATE FUNCTION message_reaction_counts_track() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'INSERT' THEN
          INSERT INTO message_reaction_counts AS c (channel_id, message_id, emoji, count, first_at)
          VALUES (NEW.channel_id, NEW.message_id, NEW.emoji, 1, NEW.inserted_at)
          ON CONFLICT (channel_id, message_id, emoji) DO UPDATE SET count = c.count + 1;
        ELSE
          DELETE FROM message_reaction_counts
          WHERE channel_id = OLD.channel_id AND message_id = OLD.message_id AND emoji = OLD.emoji
            AND count = 1;

          IF NOT FOUND THEN
            UPDATE message_reaction_counts SET count = count - 1
            WHERE channel_id = OLD.channel_id AND message_id = OLD.message_id AND emoji = OLD.emoji;
          END IF;
        END IF;

        RETURN NULL;
      END $$
      """,
      "DROP FUNCTION message_reaction_counts_track()"
    )

    execute(
      """
      CREATE TRIGGER message_reaction_counts AFTER INSERT OR DELETE ON message_reactions
      FOR EACH ROW EXECUTE FUNCTION message_reaction_counts_track()
      """,
      "DROP TRIGGER message_reaction_counts ON message_reactions"
    )

    # Прежние версии текста (Р42, Р48): до 100 на сообщение.
    create table(:message_revisions, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :channel_id, :bigint, null: false

      add :message_id,
          references(:messages,
            column: :id,
            type: :bigint,
            with: [channel_id: :channel_id],
            on_delete: :delete_all
          ),
          null: false

      add :content, :text, null: false
      add :created_at, :timestamptz, null: false
    end

    create index(:message_revisions, [:channel_id, :message_id, :created_at])

    # Голова потока канала: последний pts и последнее сообщение; последний
    # выданный id — чтобы id не пошли назад после перезапуска с отставшими
    # часами; горизонт — самый старый pts, от которого журнал ещё даёт разницу.
    create table(:channel_states, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :pts, :bigint, null: false, default: 0
      add :last_message_id, :bigint, null: false, default: 0
      add :last_issued_id, :bigint, null: false, default: 0
      add :horizon_pts, :bigint, null: false, default: 0
    end

    # Журнал изменений канала (Р19, Р38): upsert — сообщения целиком, delete —
    # надгробия.
    create table(:channel_changes, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :pts, :bigint, primary_key: true
      add :op, :smallint, null: false
      add :message_ids, {:array, :bigint}, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:channel_changes, [:inserted_at])
    create constraint(:channel_changes, :op, check: "op IN (1, 2)")

    # Прочитанное. Строки нет — отсчёт от вступления. У канала сообщества —
    # `guild_id`: выход из сообщества уносит прочитанное каскадом через участие.
    create table(:read_states, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true

      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :guild_id, :bigint
      add :last_read_message_id, :bigint, null: false, default: 0
      add :mention_count, :integer, null: false, default: 0
    end

    create index(:read_states, [:channel_id])

    execute """
            ALTER TABLE read_states ADD CONSTRAINT read_states_member_fkey
            FOREIGN KEY (guild_id, user_id) REFERENCES members (guild_id, user_id)
            ON DELETE CASCADE
            """,
            "ALTER TABLE read_states DROP CONSTRAINT read_states_member_fkey"
  end
end
