defmodule Kitsulan.Schema do
  @moduledoc """
  Общее для схем ядра: первичный ключ — Snowflake (`bigint`), который
  выдаёт `Kitsulan.Snowflake`, а не база; время — `utc_datetime_usec`.
  """

  defmacro __using__(_opts) do
    quote do
      use Ecto.Schema
      @primary_key {:id, :id, autogenerate: false}
      @foreign_key_type :id
      @timestamps_opts [type: :utc_datetime_usec]
    end
  end
end
