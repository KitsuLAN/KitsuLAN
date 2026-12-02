defmodule Kitsulan.Error do
  @moduledoc """
  Ошибка домена ядра. Коды совпадают с `common.v1.ErrorCode`; к Protobuf и
  конверту Connect её приводит `KitsulanWeb.Connect`, контексты о транспорте
  не знают.
  """

  @type code ::
          :invalid_argument
          | :unauthenticated
          | :permission_denied
          | :not_found
          | :already_exists
          | :conflict
          | :rate_limited
          | :limit_exceeded
          | :failed_precondition
          | :unavailable
          | :internal

  @type rate_limit_scope :: :command | :channel | :client | nil

  @type t :: %__MODULE__{
          code: code(),
          message: String.t(),
          field_violations: [{field :: String.t(), description :: String.t()}],
          retry_after_ms: non_neg_integer(),
          rate_limit_scope: rate_limit_scope(),
          rate_limit_scope_id: non_neg_integer(),
          details: [struct()]
        }

  defstruct code: :internal,
            message: "",
            field_violations: [],
            retry_after_ms: 0,
            rate_limit_scope: nil,
            rate_limit_scope_id: 0,
            # Сообщения Protobuf сверх `common.v1.Error` для `details` конверта
            # Connect. Кладёт их слой RPC: контексты о контракте не знают.
            details: []

  @spec new(code(), String.t(), keyword()) :: t()
  def new(code, message, opts \\ []), do: struct!(%__MODULE__{code: code, message: message}, opts)

  @doc "Нарушение правила поля запроса."
  @spec invalid(String.t(), String.t()) :: t()
  def invalid(field, description) do
    new(:invalid_argument, description, field_violations: [{field, description}])
  end
end
