defmodule Kitsulan.JsonList do
  @moduledoc """
  Список в одном `jsonb` (Р311): превью ссылок и стикеры сообщения, вложения в `message_views`.
  `{:array, :map}` в Ecto — это `jsonb[]`, а `:map` принимает только карты; здесь — массив JSON
  целиком, ключи карт — строки.
  """
  use Ecto.Type

  @impl true
  def type, do: :map

  @impl true
  def cast(list) when is_list(list), do: {:ok, list}
  def cast(_), do: :error

  @impl true
  def load(list) when is_list(list), do: {:ok, list}
  def load(_), do: :error

  @impl true
  def dump(list) when is_list(list), do: {:ok, list}
  def dump(_), do: :error
end
