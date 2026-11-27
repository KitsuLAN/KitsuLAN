defmodule Kitsulan.Messages.Reaction do
  @moduledoc """
  Реакция пользователя на сообщение (Р75): одна на эмодзи. Сводка — сколько
  каким эмодзи — живёт в строке сообщения (`reaction_emojis`,
  `reaction_counts`); эти строки нужны для «поставил ли сам» и повтора.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "message_reactions" do
    field :channel_id, :id, primary_key: true
    field :message_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :emoji, :string, primary_key: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
