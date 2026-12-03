defmodule Kitsulan.Command do
  @moduledoc """
  Команда процесса места (сообщества, личного канала) — данными: `{модуль, функция, аргументы}`, к
  аргументам спереди добавляется состояние места. В кластере ядра (Р342, Р343) команда может уйти в
  процесс на другом узле, а при обновлении по одной копии — на узел другой версии: замыкание там не
  исполнить, а имя функции с данными — можно. Замыкание `fn state -> … end` годится только на месте
  (тесты).
  """

  @type t :: {module(), atom(), list()} | (term() -> term())

  @doc "Исполнить команду над состоянием места."
  @spec apply(t(), term()) :: term()
  def apply({module, fun, args}, state), do: Kernel.apply(module, fun, [state | args])
  def apply(fun, state) when is_function(fun, 1), do: fun.(state)
end
