defmodule Kitsulan.Repo.Migrations.AppRole do
  use Ecto.Migration

  # Две роли (Р314): владелец базы (`kitsulan`) — миграции, бэкап, проверка восстановления; рабочая роль
  # ядра — `<владелец>_app` (`kitsulan_app`), её создаёт запускатель образа Postgres. Рабочая роль читает и
  # пишет данные, но не меняет схему, не очищает (`TRUNCATE`) и не удаляет таблицы. Поток канала
  # (сообщения и их дети, головы каналов, журнал, прочитанное, запасной генератор) она только читает —
  # пишет функциями `SECURITY DEFINER` (шаг 4 Р311); правки строки на месте, не трогающие поток (превью
  # ссылок, звонок, версия релиза, сведения о вложении), — правом на колонки. Журнал аудита — только
  # добавление и чтение; старое по сроку убирает функция.
  def up do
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
    execute "DROP FUNCTION grant_app_role()"
    execute "ALTER VIEW message_views RESET (security_invoker)"
    execute "DROP FUNCTION sweep_audit_log()"
  end
end
