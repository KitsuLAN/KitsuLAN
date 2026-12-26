defmodule KitsulanWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use KitsulanWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint KitsulanWeb.Endpoint

      use KitsulanWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import KitsulanWeb.ConnCase
    end
  end

  setup tags do
    if mode = tags[:media_filter] do
      false = tags.async
      previous = Application.fetch_env!(:kitsulan, :media_filter_mode)
      Application.put_env(:kitsulan, :media_filter_mode, mode)
      on_exit(fn -> Application.put_env(:kitsulan, :media_filter_mode, previous) end)
    end

    Kitsulan.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
