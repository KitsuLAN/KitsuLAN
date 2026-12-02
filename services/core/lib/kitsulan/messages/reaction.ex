defmodule Kitsulan.Messages.Reaction do
  @moduledoc """
  Реакция пользователя на сообщение (Р75): одна на эмодзи. Сводку — сколько
  каким эмодзи — ведёт триггер в `message_reaction_counts` (Р311), сообщение
  читает её через `message_views`; эти строки нужны для «поставил ли сам» и
  повтора.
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
