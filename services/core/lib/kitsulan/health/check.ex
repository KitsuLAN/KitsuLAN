defmodule Kitsulan.Health.Check do
  @moduledoc """
  Проверка состояния сервера (`Kitsulan.Health`). Отчёт — карта со `status` (строкой: `ok` и
  свои значения проверки) и полями проверки; в `/readyz` уходит без списков.
  """

  @doc "Имя в общем отчёте: `:clock`, `:disk`, `:backup`."
  @callback name() :: atom()

  @doc "Отчёт до первой проверки."
  @callback initial() :: map()

  @doc "Через сколько миллисекунд после старта проверять впервые; `nil` — не проверять вовсе."
  @callback first_ms() :: non_neg_integer() | nil

  @doc "Как часто проверять потом."
  @callback every_ms() :: pos_integer()

  @doc "Проверить — отчёт."
  @callback run() :: map()

  @doc "Предупреждение в журнал по отчёту; `nil` — всё в порядке."
  @callback warning(map()) :: String.t() | nil
end
