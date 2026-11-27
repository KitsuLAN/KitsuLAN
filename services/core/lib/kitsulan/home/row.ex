defmodule Kitsulan.Home.Row do
  @moduledoc "Главная инстанса — одна строка (`id = 1`): версия и страница Protobuf."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :integer, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "instance_home" do
    field :version, :integer, default: 0

    # `home.v1.HomePage` — страница целиком; ядро её только проверяет и хранит.
    field :page, :binary
    field :updated_by, :integer
    timestamps()
  end
end
