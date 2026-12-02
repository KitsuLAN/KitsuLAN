defmodule Kitsulan.Repo.Migrations.AppRole do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Функции, которые пишут поток канала (шаг 4 Р311), — от владельца: рабочая роль таблицы потока только
  # читает.
  @stream_writers [
    "send_message(bigint, bigint, bigint, bigint, text, bigint, bigint, bigint[], bigint[], boolean, jsonb, jsonb, smallint, jsonb, bigint[], bigint[], bigint[])",
    "edit_message(bigint, bigint, text, timestamptz, jsonb, jsonb, bigint, bigint[], bigint[], boolean)",
    "delete_messages(bigint, bigint[])",
    "touch_message(bigint, bigint)",
    "react(bigint, bigint, bigint, text, bigint, boolean, int)",
    "clear_reactions(bigint, bigint, text, bigint)",
    "pin_message(bigint, bigint, boolean, int)",
    "ack_read(bigint, bigint, bigint, bigint, bigint, boolean, boolean, bigint[], int)"
  ]

  # Две роли (Р314): владелец базы (`kitsulan`) — миграции, бэкап, проверка восстановления; рабочая роль
  # ядра — `<владелец>_app` (`kitsulan_app`), её создаёт запускатель образа Postgres. Рабочая роль читает и
  # пишет данные, но не меняет схему, не очищает (`TRUNCATE`) и не удаляет таблицы. Поток канала
  # (сообщения и их дети, головы каналов, журнал, прочитанное, запасной генератор) она только читает —
  # пишет функциями `SECURITY DEFINER` (шаг 4 Р311); правки строки на месте, не трогающие поток (превью
  # ссылок, звонок, версия релиза, сведения о вложении), — правом на колонки. Журнал аудита — только
  # добавление и чтение; старое по сроку убирает функция.
  def up do
    for function <- @stream_writers, do: execute("ALTER FUNCTION #{function} #{@definer}")

    # Записи потока, которые ядро делало само, — тоже функциями.

    # Отметка прочитанного без пересчёта упоминаний — побывавшим в звонке (`Kitsulan.Direct.Call`): только
    # растёт, упоминаний после неё нет.
    execute("""
    CREATE FUNCTION mark_read(p_user bigint, p_guild bigint, p_channel bigint, p_message bigint)
      RETURNS void LANGUAGE sql #{@definer} AS $$
      INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
      VALUES (p_user, p_guild, p_channel, p_message, 0)
      ON CONFLICT (user_id, channel_id) DO UPDATE
        SET last_read_message_id = GREATEST(r.last_read_message_id, EXCLUDED.last_read_message_id),
            mention_count = 0
    $$
    """)

    # Прочитанное человека — всё (надгробие учётной записи, Р287).
    execute("""
    CREATE FUNCTION forget_read_states(p_user bigint) RETURNS void LANGUAGE sql #{@definer} AS $$
      DELETE FROM read_states WHERE user_id = p_user
    $$
    """)

    # Уборка (`Kitsulan.Janitor`): порция сообщений стёртого канала — с детьми каскадом, файлы вложений —
    # в очередь триггером, картинки превью — здесь. Ответ — сколько удалено.
    execute("""
    CREATE FUNCTION purge_channel_messages(p_channel bigint, p_batch int)
      RETURNS int LANGUAGE plpgsql #{@definer} AS $$
      DECLARE v_count int; v_embeds jsonb;
      BEGIN
        WITH gone AS (
          DELETE FROM messages m
          WHERE m.channel_id = p_channel
            AND m.id IN (SELECT x.id FROM messages x WHERE x.channel_id = p_channel LIMIT p_batch)
          RETURNING m.embeds
        )
        SELECT count(*), coalesce(jsonb_agg(e) FILTER (WHERE e IS NOT NULL), '[]')
        INTO v_count, v_embeds
        FROM gone g LEFT JOIN LATERAL jsonb_array_elements(g.embeds) e ON true;

        PERFORM release_embed_images(v_embeds);
        RETURN v_count;
      END $$
    """)

    # Журнал старше срока и горизонт головы потока — одним запросом: голова помнит, после какого pts
    # журнал ещё даёт разницу (Р38). Ответ — сколько записей ушло.
    execute("""
    CREATE FUNCTION trim_channel_changes(p_before timestamptz)
      RETURNS bigint LANGUAGE sql #{@definer} AS $$
      WITH gone AS (
        DELETE FROM channel_changes WHERE inserted_at < p_before RETURNING channel_id, pts
      ), heads AS (
        UPDATE channel_states s SET horizon_pts = GREATEST(s.horizon_pts, g.pts)
        FROM (SELECT channel_id, max(pts) AS pts FROM gone GROUP BY channel_id) g
        WHERE s.channel_id = g.channel_id
        RETURNING 1
      )
      SELECT count(*) FROM gone
    $$
    """)

    # Аудит старше срока из настроек инстанса (Р149), но не моложе суток: чтобы стереть свежие следы,
    # рабочей роли мало и поменять срок, и вызвать уборку. Ответ — сколько ушло.
    execute """
    CREATE FUNCTION sweep_audit_log() RETURNS bigint
      LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
      WITH gone AS (
        DELETE FROM audit_log
        WHERE inserted_at < now() - make_interval(days => GREATEST(
          (SELECT s.audit_log_days FROM instance_settings s WHERE s.id = 1), 1))
        RETURNING 1
      )
      SELECT count(*) FROM gone
    $$
    """

    # Сообщение читается через представление правами того, кто читает: права рабочей роли на колонки
    # `messages` действуют и при правке через `message_views`.
    execute "ALTER VIEW message_views SET (security_invoker = true)"

    # Права рабочей роли — функцией: её же зовёт `Kitsulan.Release.migrate/0` после миграций, так что
    # роль, созданная позже базы, их получит. Роли нет (разработка, база одной ролью) — ничего.
    execute """
    CREATE FUNCTION grant_app_role() RETURNS text LANGUAGE plpgsql AS $$
    DECLARE app text := current_user || '_app';
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = app) THEN
        RETURN NULL;
      END IF;

      EXECUTE format('GRANT USAGE ON SCHEMA public TO %I', app);
      EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO %I', app);
      EXECUTE format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO %I', app);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public
                      GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO %I', app);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO %I', app);

      -- Поток канала — только функциями.
      EXECUTE format('REVOKE INSERT, UPDATE, DELETE ON messages, message_views, message_user_mentions,
                      message_role_mentions, message_reactions, message_reaction_counts, message_attachments,
                      message_revisions, channel_states, channel_changes, read_states FROM %I', app);
      EXECUTE format('REVOKE ALL ON snowflake_fallback FROM %I', app);

      -- Правки на месте, не трогающие поток (pts и журнал — `touch_message`).
      EXECUTE format('GRANT UPDATE (embeds, embeds_suppressed, call_participant_ids, call_ended_at, release)
                      ON messages, message_views TO %I', app);
      EXECUTE format('GRANT UPDATE (spoiler, description, pinned, held_until) ON message_attachments TO %I', app);

      -- Аудит — только добавление и чтение.
      EXECUTE format('REVOKE UPDATE, DELETE ON audit_log FROM %I', app);

      RETURN app;
    END $$
    """

    execute "REVOKE EXECUTE ON FUNCTION grant_app_role() FROM PUBLIC"
    execute "SELECT grant_app_role()"
  end

  def down do
    for function <- [
          "mark_read(bigint, bigint, bigint, bigint)",
          "forget_read_states(bigint)",
          "purge_channel_messages(bigint, int)",
          "trim_channel_changes(timestamptz)"
        ],
        do: execute("DROP FUNCTION #{function}")

    for function <- @stream_writers,
        do: execute("ALTER FUNCTION #{function} SECURITY INVOKER RESET search_path")

    execute "DROP FUNCTION grant_app_role()"
    execute "ALTER VIEW message_views RESET (security_invoker)"
    execute "DROP FUNCTION sweep_audit_log()"
  end
end
