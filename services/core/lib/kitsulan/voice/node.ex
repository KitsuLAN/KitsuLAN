defmodule Kitsulan.Voice.Node do
  @moduledoc """
  Голосовой узел, добавленный администратором (Р341): LiveKit на сервере друга. Встроенного узла
  инстанса здесь нет — он из окружения ядра (`Kitsulan.Voice.Nodes.builtin/0`).
  """
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "voice_nodes" do
    field :name, :string
    # Флаг страны — эмодзи; пусто — без флага.
    field :emoji, :string, default: ""

    # Адрес узла для клиентов (`https://…`): сигналинг — тот же адрес со схемой `wss://`.
    field :url, :string

    # Адрес Server API для ядра, если он другой (узел в одной сети с ядром); пусто — `url`.
    field :api_url, :string, default: ""
    field :api_key, :string
    field :api_secret, :string
    field :e2ee_only, :boolean, default: true
    field :enabled, :boolean, default: true
    timestamps()
  end
end
