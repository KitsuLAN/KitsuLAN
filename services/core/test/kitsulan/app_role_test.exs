defmodule Kitsulan.AppRoleTest do
  @moduledoc """
  Р314: рабочая роль ядра. Весь набор и так идёт ею (`Kitsulan.DataCase`); здесь — чего она не может:
  менять схему, очищать таблицы, писать поток канала мимо функций, править и удалять аудит.
  """
  use Kitsulan.DataCase, async: true

  alias Kitsulan.Messages.Store
  alias Kitsulan.Repo

  # Отказ — в точке сохранения: транзакция теста продолжается.
  defp denied(sql, params \\ []) do
    error =
      assert_raise Postgrex.Error, fn -> Repo.transaction(fn -> Repo.query!(sql, params) end) end

    assert error.postgres.code == :insufficient_privilege, "#{sql}: #{inspect(error.postgres)}"
  end

  setup do
    [author, channel] = for _ <- 1..2, do: Kitsulan.Snowflake.next_id()

    Repo.query!(
      "INSERT INTO users (id, username, inserted_at, updated_at) VALUES ($1, $2, now(), now())",
      [
        author,
        "author#{rem(author, 100_000)}"
      ]
    )

    Repo.query!("INSERT INTO channels (id, kind, inserted_at) VALUES ($1, 1, now())", [channel])

    %{message: message} =
      Store.send!(%{channel_id: channel, author_id: author, content: "есть"}, nil)

    %{channel: channel, message: message}
  end

  test "the schema is not the core's: no tables created, dropped or truncated" do
    denied("CREATE TABLE intruder (id int)")
    denied("DROP TABLE users")
    denied("TRUNCATE users")
    denied("ALTER TABLE users ADD COLUMN intruder int")
  end

  test "the channel stream is written only through functions", %{channel: channel, message: m} do
    denied(
      "INSERT INTO messages (channel_id, id, content, created_pts, inserted_at) VALUES ($1, 1, '', 1, now())",
      [channel]
    )

    denied("UPDATE messages SET content = 'подмена' WHERE id = $1", [m.id])
    denied("UPDATE message_views SET content = 'подмена' WHERE id = $1", [m.id])
    denied("DELETE FROM messages WHERE id = $1", [m.id])
    denied("UPDATE channel_states SET pts = 0 WHERE channel_id = $1", [channel])
    denied("DELETE FROM channel_changes WHERE channel_id = $1", [channel])
    denied("UPDATE read_states SET mention_count = 99")
    denied("SELECT * FROM snowflake_fallback")
    denied("SELECT grant_app_role()")

    # Правки на месте, не трогающие поток, — можно (права на колонки).
    assert %{num_rows: 1} =
             Repo.query!("UPDATE message_views SET embeds_suppressed = true WHERE id = $1", [m.id])

    # Функции потока — можно: они пишут от владельца.
    assert is_integer(Store.delete!(channel, [m.id]))
  end

  test "the audit log only grows" do
    :ok = Kitsulan.Audit.instance!(:cli, %{kind: "test.event"})
    denied("UPDATE audit_log SET kind = 'подмена'")
    denied("DELETE FROM audit_log")

    # Уборка по сроку — функцией: свежее она не трогает.
    assert Kitsulan.Audit.sweep() == 0
    assert %{rows: [[1]]} = Repo.query!("SELECT count(*) FROM audit_log")
  end
end
