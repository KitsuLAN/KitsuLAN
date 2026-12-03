defmodule Kitsulan.Instance.SetupCode do
  @moduledoc """
  Код первоначальной настройки (Р27). Пока инстанс не настроен, ядро при
  каждом запуске выдаёт новый код и пишет его в свой лог: стать первым
  администратором может только тот, кто видит лог сервера. В памяти — только
  хеш кода; после настройки он стирается.

  В кластере ядра (Р342) свой код у каждого узла — годится любой: запрос мог прийти не на тот узел,
  чей журнал читает администратор. После настройки стирается на всех.
  """

  alias Kitsulan.Secret

  @key {__MODULE__, :hash}

  @spec issue() :: String.t()
  def issue do
    code = Secret.code()
    :persistent_term.put(@key, Secret.code_hash(code))
    code
  end

  @spec valid?(String.t()) :: boolean()
  def valid?(code) do
    hash = Secret.code_hash(code)

    valid_here?(hash) or
      Enum.any?(
        :erpc.multicall(Kitsulan.Cluster.others(), __MODULE__, :valid_here?, [hash], 5_000),
        &match?({:ok, true}, &1)
      )
  end

  @doc false
  def valid_here?(hash) do
    case :persistent_term.get(@key, nil) do
      nil -> false
      own -> :crypto.hash_equals(own, hash)
    end
  end

  @spec clear() :: :ok
  def clear do
    clear_here()
    :erpc.multicall(Kitsulan.Cluster.others(), __MODULE__, :clear_here, [], 5_000)
    :ok
  end

  @doc false
  def clear_here do
    :persistent_term.erase(@key)
    :ok
  end
end
