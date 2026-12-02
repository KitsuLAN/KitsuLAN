defmodule Kitsulan.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Kitsulan.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias Kitsulan.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Kitsulan.DataCase
    end
  end

  setup tags do
    Kitsulan.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Kitsulan.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    # Ядро работает рабочей ролью (Р314) — и тесты тоже: так весь набор проверяет, что её прав хватает.
    # Владельцем — только тесты с меткой `:owner`, которые сами кладут данные в таблицы потока канала.
    unless tags[:owner], do: Kitsulan.Repo.query!("SET LOCAL ROLE #{app_role()}")
  end

  @doc """
  Данные теста в таблицы потока канала — владельцем базы, дальше снова рабочей ролью (Р314): так
  проверяемое действие (уборка, догонка, квоты) идёт с правами ядра.
  """
  def as_owner(fun) do
    Kitsulan.Repo.query!("RESET ROLE")

    try do
      fun.()
    after
      Kitsulan.Repo.query!("SET LOCAL ROLE #{app_role()}")
    end
  end

  @doc "Рабочая роль базы в тестах: `<пользователь Repo>_app`."
  def app_role do
    ~s("#{Application.fetch_env!(:kitsulan, Kitsulan.Repo)[:username]}_app")
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
