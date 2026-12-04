defmodule Kitsulan.News.Follow do
  @moduledoc """
  Подписка текстового канала-получателя (`channel_id` сообщества `guild_id`) на новостной канал
  (`source_channel_id` сообщества `source_guild_id`, Р359): публикации новостного приходят в получатель
  копиями (`Kitsulan.News`). `creator_id` — кто подписал; nil — учётной записи больше нет.
  """
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "channel_follows" do
    field :source_guild_id, :id
    field :source_channel_id, :id
    field :guild_id, :id
    field :channel_id, :id
    field :creator_id, :id
    field :inserted_at, :utc_datetime_usec
  end
end
