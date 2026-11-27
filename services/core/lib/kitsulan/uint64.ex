defmodule Kitsulan.UInt64 do
  @moduledoc """
  Беззнаковое 64-битное число контракта (`fixed64`, например `nonce`) в
  знаковом `bigint` Postgres: числа от 2^63 хранятся со сдвигом на 2^64 —
  та же раскладка битов, что у `int64`. Равенство сохраняется, порядок —
  нет: по такому полю ищут, но не сортируют.
  """
  use Ecto.Type

  import Bitwise

  @max (1 <<< 64) - 1
  @half 1 <<< 63
  @wrap 1 <<< 64

  @impl true
  def type, do: :bigint

  @impl true
  def cast(value) when is_integer(value) and value in 0..@max, do: {:ok, value}
  def cast(_value), do: :error

  @impl true
  def dump(value) when is_integer(value) and value in 0..@max,
    do: {:ok, if(value >= @half, do: value - @wrap, else: value)}

  def dump(_value), do: :error

  @impl true
  def load(value) when is_integer(value), do: {:ok, if(value < 0, do: value + @wrap, else: value)}
  def load(_value), do: :error
end
