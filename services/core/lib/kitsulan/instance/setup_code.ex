defmodule Kitsulan.Instance.SetupCode do
  @moduledoc """
  Код первоначальной настройки (Р27). Пока инстанс не настроен, ядро при
  каждом запуске выдаёт новый код и пишет его в свой лог: стать первым
  администратором может только тот, кто видит лог сервера. В памяти — только
  хеш кода; после настройки он стирается.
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
    case :persistent_term.get(@key, nil) do
      nil -> false
      hash -> :crypto.hash_equals(hash, Secret.code_hash(code))
    end
  end

  @spec clear() :: :ok
  def clear do
    :persistent_term.erase(@key)
    :ok
  end
end
