defmodule Kitsulan.MigrationsCompatTest do
  @moduledoc """
  Совместимые миграции (Р354). Кластер обновляется по одной копии (`deploy/roll-core.sh`, Helm): первая новая
  копия выполняет миграции, а старые ещё работают — с уже новой схемой. Поэтому миграция расширяет: новая
  колонка, функция с новой подписью рядом со старой, пересозданное представление. Убрать или переименовать
  то, что зовёт прежний код, — следующей версией, отдельной миграцией «сужения» с атрибутом `@narrows`: что
  уходит и почему прежний код этого уже не зовёт.

  Проверяются миграции новее `@since` — последней до правила; Р351 ещё удаляла прежнюю `send_message` сразу.
  Миграции с SQL пишутся через `up/0` и `down/0`: у `change/0` откат лежит в том же тексте, его не отличить.
  """
  use ExUnit.Case, async: true

  @since 20_261_204_020_000
  @migrations Path.expand("../../priv/repo/migrations", __DIR__)

  @destructive [
    ~r/\bDROP\s+(FUNCTION|TABLE|COLUMN|TYPE|TRIGGER)\b/i,
    ~r/\bRENAME\s+(TO|COLUMN)\b/i,
    ~r/\bALTER\s+COLUMN\s+\S+\s+(SET\s+DATA\s+)?TYPE\b/i,
    ~r/^\s*(remove|rename|modify)\b/m,
    ~r/^\s*drop(_if_exists)?\s+table\b/m
  ]

  test "миграции новее правила не сужают схему без @narrows и пишут SQL через up/down" do
    for path <- Path.wildcard(Path.join(@migrations, "*.exs")), version(path) > @since do
      assert verdict(File.read!(path)) in [:ok, :narrows],
             "#{Path.basename(path)}: #{verdict(File.read!(path))}"
    end
  end

  test "проверка различает расширение, сужение и пересоздание представления" do
    additive = """
    def up do
      execute "ALTER TABLE messages ADD COLUMN forward jsonb"
      execute "CREATE FUNCTION send_message(p_a bigint, p_forward jsonb) RETURNS void LANGUAGE sql AS $$ $$"
    end

    def down do
      execute "DROP FUNCTION send_message(bigint, jsonb)"
      execute "ALTER TABLE messages DROP COLUMN forward"
    end
    """

    assert verdict(additive) == :ok

    # Р351 по новому правилу: прежняя функция уходит в той же версии.
    assert verdict("def up do\n  execute \"DROP FUNCTION send_message(bigint)\"\nend\n") ==
             :narrowing

    assert verdict(
             "@narrows \"прежний код уже не зовёт\"\ndef up do\n  execute \"DROP FUNCTION f(bigint)\"\nend\n"
           ) ==
             :narrows

    view = """
    def up do
      execute "DROP VIEW message_views"
      execute "CREATE VIEW message_views AS SELECT m.* FROM messages m"
    end
    """

    assert verdict(view) == :ok
    assert verdict("def up do\n  execute \"DROP VIEW message_views\"\nend\n") == :narrowing

    assert verdict("def change do\n  alter table(:x) do\n    remove :y\n  end\nend\n") ==
             :narrowing

    assert verdict(
             "def change do\n  execute(\"CREATE INDEX a ON b (c)\", \"DROP INDEX a\")\nend\n"
           ) ==
             :use_up_down
  end

  defp version(path), do: path |> Path.basename() |> Integer.parse() |> elem(0)

  # `:ok` — расширение; `:narrows` — сужение с объяснением; `:narrowing` — сужение без него;
  # `:use_up_down` — SQL в `change/0`.
  defp verdict(source) do
    cond do
      source =~ ~r/^\s*def change\b/m and source =~ ~r/\bexecute\s*\(?/ -> :use_up_down
      not narrowing?(upward(source)) -> :ok
      source =~ ~r/^\s*@narrows\b/m -> :narrows
      true -> :narrowing
    end
  end

  # Что выполняется при обновлении: всё до `down/0`.
  defp upward(source), do: source |> String.split(~r/^\s*def down\b/m, parts: 2) |> hd()

  # Пересозданное представление с тем же именем — не сужение: прежний код читает его поля по именам.
  defp narrowing?(up) do
    recreated =
      for [_, name] <- Regex.scan(~r/\bCREATE\s+(?:OR\s+REPLACE\s+)?VIEW\s+(\w+)/i, up), do: name

    dropped_views =
      for [_, name] <- Regex.scan(~r/\bDROP\s+VIEW\s+(?:IF\s+EXISTS\s+)?(\w+)/i, up), do: name

    Enum.any?(@destructive, &Regex.match?(&1, up)) or dropped_views -- recreated != []
  end
end
