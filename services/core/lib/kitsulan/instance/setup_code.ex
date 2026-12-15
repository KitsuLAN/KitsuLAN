defmodule Kitsulan.Instance.SetupCode do
  @moduledoc """
  Код первоначальной настройки выдают Boot и локальная команда kitsulan-admin setup-code.
  На узле хранится только хеш последнего кода и срок действия по монотонным часам.
  В кластере запрос может обработать другой узел. После настройки код стирается на всех.
  """

  alias Kitsulan.Secret

  @key {__MODULE__, :hash}

  @spec issue() :: String.t()
  def issue do
    code = Secret.code()
    :persistent_term.put(@key, {Secret.code_hash(code), System.monotonic_time(:second) + 600})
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
      {own, deadline} ->
        System.monotonic_time(:second) < deadline and :crypto.hash_equals(own, hash)

      _ ->
        false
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
