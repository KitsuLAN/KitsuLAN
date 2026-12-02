defmodule Kitsulan.Time do
  @moduledoc """
  Время протокола и базы (Р311): протокол несёт миллисекунды Unix (0 — «нет»), база — `timestamptz`
  (`NULL` — «нет»). Здесь — перевод на границе и сравнение «кто позже», где «нет» — раньше всего.
  """

  @doc "Миллисекунды протокола → время; 0 и меньше — нет."
  @spec from_ms(integer() | nil) :: DateTime.t() | nil
  def from_ms(ms) when is_integer(ms) and ms > 0,
    do: DateTime.from_unix!(ms * 1000, :microsecond)

  def from_ms(_), do: nil

  @doc "Время → миллисекунды протокола; нет — 0."
  @spec to_ms(DateTime.t() | nil) :: non_neg_integer()
  def to_ms(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond)
  def to_ms(nil), do: 0

  @doc "`a` позже `b`; нет — раньше любого времени."
  @spec after?(DateTime.t() | nil, DateTime.t() | nil) :: boolean()
  def after?(nil, _b), do: false
  def after?(_a, nil), do: true
  def after?(a, b), do: DateTime.compare(a, b) == :gt

  @doc "Позднее из двух; нет — раньше любого."
  @spec latest(DateTime.t() | nil, DateTime.t() | nil) :: DateTime.t() | nil
  def latest(a, b), do: if(after?(b, a), do: b, else: a)
end
