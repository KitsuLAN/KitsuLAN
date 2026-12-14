defmodule Kitsulan.Repo.Migrations.PersonalNotes do
  use Ecto.Migration

  def up do
    drop constraint(:direct_channels, :ordered_pair)

    create constraint(:direct_channels, :ordered_pair,
             check:
               "low_user_id < high_user_id OR (low_user_id = high_user_id AND id = low_user_id)"
           )

    # Запись появляется атомарно с аккаунтом, включая регистрации со старых узлов при обновлении.
    execute """
    CREATE FUNCTION create_personal_notes() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO channels (id, kind, inserted_at) VALUES (NEW.id, 2, now());
      INSERT INTO direct_channels (id, low_user_id, high_user_id) VALUES (NEW.id, NEW.id, NEW.id);
      INSERT INTO direct_participants (channel_id, user_id, peer_id, visible, joined_at)
        VALUES (NEW.id, NEW.id, NEW.id, true, now());
      RETURN NEW;
    END
    $$
    """

    execute """
    CREATE TRIGGER personal_notes AFTER INSERT ON users
      FOR EACH ROW EXECUTE FUNCTION create_personal_notes()
    """

    execute "INSERT INTO channels (id, kind, inserted_at) SELECT id, 2, now() FROM users"

    execute "INSERT INTO direct_channels (id, low_user_id, high_user_id) SELECT id, id, id FROM users"

    # Существующие клиенты должны получить канал даже при частичной синхронизации.
    execute """
    WITH heads AS (
      INSERT INTO account_states (user_id, version) SELECT id, 1 FROM users
      ON CONFLICT (user_id) DO UPDATE SET version = account_states.version + 1
      RETURNING user_id, version
    )
    INSERT INTO direct_participants (channel_id, user_id, peer_id, visible, joined_at, version)
      SELECT user_id, user_id, user_id, true, now(), version FROM heads
    """
  end

  # Если канал уже использовали, ограничение остановит откат без потери записей.
  def down do
    execute "DROP TRIGGER personal_notes ON users"
    execute "DROP FUNCTION create_personal_notes()"

    execute """
    DELETE FROM channels c USING direct_channels d
    WHERE c.id = d.id AND d.low_user_id = d.high_user_id
      AND NOT EXISTS (SELECT 1 FROM channel_states s WHERE s.channel_id = c.id)
    """

    drop constraint(:direct_channels, :ordered_pair)
    create constraint(:direct_channels, :ordered_pair, check: "low_user_id < high_user_id")
  end
end
