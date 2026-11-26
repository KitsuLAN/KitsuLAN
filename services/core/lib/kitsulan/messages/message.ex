defmodule Kitsulan.Messages.Message do
  @moduledoc "Сообщение канала. Id — Snowflake: внутри канала строго растёт."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "messages" do
    field :channel_id, :id
    field :guild_id, :id
    field :author_id, :id
    field :content, :string
    field :edited_at, :utc_datetime_usec
    field :edit_issued_at_ms, :integer, default: 0
    field :reply_to_id, :id
    field :mention_user_ids, {:array, :integer}, default: []
    field :mention_role_ids, {:array, :integer}, default: []
    field :mention_everyone, :boolean, default: false
    field :nonce, :integer, default: 0
    field :created_pts, :integer
    timestamps(updated_at: false)
  end
end
