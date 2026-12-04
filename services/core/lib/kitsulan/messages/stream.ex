defmodule Kitsulan.Messages.Stream do
  @moduledoc """
  Поток канала — общая строка канала сообщества, личного и ветки (Р84, Р360, таблица
  `channels`). На неё ссылаются сообщения, голова потока, журнал,
  прочитанное и настройки уведомлений. Поля сообщества — в
  `Kitsulan.Guilds.Channel`, пара личного — в `Kitsulan.Direct.Channel`.
  """
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "channels" do
    field :kind, Ecto.Enum, values: [guild: 1, direct: 2, thread: 3]
    timestamps(updated_at: false)
  end

  @doc "Новый поток; вызывать в транзакции, где создаётся сам канал."
  @spec insert!(non_neg_integer(), :guild | :direct | :thread) :: t()
  def insert!(id, kind), do: Kitsulan.Repo.insert!(%__MODULE__{id: id, kind: kind})
end
