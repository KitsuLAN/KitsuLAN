defmodule Kitsulan.Messages.ReadState do
  @moduledoc """
  Прочитанное пользователем в канале. Строки нет — отсчёт от вступления в
  гильдию (Snowflake момента вступления): старое до вступления не
  непрочитанное.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "read_states" do
    field :user_id, :id, primary_key: true
    field :channel_id, :id, primary_key: true
    field :last_read_message_id, :integer, default: 0
    field :mention_count, :integer, default: 0
  end
end
