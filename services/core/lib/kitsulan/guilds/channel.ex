defmodule Kitsulan.Guilds.Channel do
  @moduledoc "Канал гильдии. Переопределения прав — `overwrites` (без своих — от категории, Р34)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  # Числа 1–3 — значения guild.v1.ChannelKind; 4 — личный канал (Ш4б), его
  # `guild_id` — nil, наружу он виден как direct.v1.DirectChannel.
  schema "channels" do
    field :guild_id, :id
    field :parent_id, :id
    field :kind, Ecto.Enum, values: [text: 1, voice: 2, category: 3, direct: 4]
    field :name, :string
    field :topic, :string, default: ""
    field :position, :integer, default: 0

    # Публичный архив (Р40, Р47): открыт с public_since_ms; 0 — вся история.
    field :public_archive, :boolean, default: false
    field :public_since_ms, :integer, default: 0
    field :nsfw, :boolean, default: false
    # Медленный режим (Р44); 0 — выключен.
    field :slowmode_ms, :integer, default: 0

    # Мягкое удаление (REVIEW_db.md § 7.3): канала уже нет, сообщения стирает уборка.
    field :deleted_at, :utc_datetime_usec
    field :overwrites, {:array, :any}, virtual: true, default: []
    timestamps()
  end
end
