defmodule Kitsulan.ReleaseTest do
  @moduledoc """
  Права рабочей роли после миграций (`Kitsulan.Release.migrate/0`): копии ядра, запущенные разом, выдают их
  одновременно. Соединения — вне песочницы и ролью владельца: выдача фиксируется по-настоящему, но права те
  же, что уже выдали миграции, — база тестов не меняется.
  """
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Kitsulan.Release
  alias Kitsulan.Repo

  @grant "SELECT grant_app_role()"
  @lock ~s|LOCK TABLE "schema_migrations" IN SHARE UPDATE EXCLUSIVE MODE|

  test "a bare grant_app_role() fails while another copy is granting" do
    holder = hold_grant(nil)
    racer = unboxed(fn -> Repo.query(@grant) end)

    await_waiting(@grant)
    commit(holder)

    assert {:error, %Postgrex.Error{postgres: error}} = Task.await(racer)
    assert %{code: :internal_error, message: "tuple concurrently updated"} = error
  end

  test "Release.grant_app_role/1 waits for another copy's grant or migration, then grants" do
    holder = hold_grant(@lock)
    racer = unboxed(fn -> Release.grant_app_role(Repo) end)

    await_waiting(@lock)
    refute Task.yield(racer, 100)
    commit(holder)

    assert Task.await(racer) == Application.fetch_env!(:kitsulan, Repo)[:username] <> "_app"
  end

  # Другая копия: выдала права (под блокировкой миграций или без неё) и ещё не зафиксировала.
  defp hold_grant(lock) do
    test = self()

    holder =
      unboxed(fn ->
        Repo.transaction(fn ->
          if lock, do: Repo.query!(lock)
          Repo.query!(@grant)
          send(test, {:granted, self()})

          receive do
            :commit -> :ok
          end
        end)
      end)

    pid = holder.pid
    assert_receive {:granted, ^pid}
    holder
  end

  defp commit(holder) do
    send(holder.pid, :commit)
    assert {:ok, :ok} = Task.await(holder)
  end

  defp unboxed(fun), do: Task.async(fn -> Sandbox.unboxed_run(Repo, fun) end)

  # Вторая копия дошла до `sql` и ждёт блокировку первой.
  defp await_waiting(sql, tries \\ 250) do
    %{rows: [[waiting]]} =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!(
          """
          SELECT count(*) FROM pg_stat_activity
          WHERE datname = current_database() AND wait_event_type = 'Lock' AND query = $1
          """,
          [sql]
        )
      end)

    cond do
      waiting > 0 ->
        :ok

      tries == 0 ->
        flunk("#{sql} не ждёт блокировку")

      true ->
        Process.sleep(20)
        await_waiting(sql, tries - 1)
    end
  end
end
