defmodule Kitsulan.Guilds.Lobby do
  @moduledoc """
  Лобби сообщества (Ш5.4в2, Р169) — строка на сообщество: версия и страница
  `page.v1.Page` целиком; ядро её только проверяет и хранит.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:guild_id, :integer, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "guild_lobbies" do
    field :version, :integer
    field :page, :binary
    field :updated_by, :integer
    timestamps()
  end
end
