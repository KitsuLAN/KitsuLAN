defmodule KitsulanWeb.Rpc.Limits do
  @moduledoc """
  Пределы частоты команд, которые можно перебирать: вход, восстановление,
  регистрация, настройка инстанса, подтверждение паролем. Ключи — по адресу клиента и по имени пользователя;
  срабатывает первый исчерпанный.

  Адрес — `conn.remote_ip`. За обратным прокси нужен его заголовок с
  настоящим адресом — это часть стратегии TLS к Ш9.
  """

  alias Kitsulan.{Error, RateLimit}

  @minute 60_000

  # {попыток, окно} на адрес и на имя пользователя.
  @rules %{
    login: {20, 10},
    recover: {10, 5},
    register: {10, nil},
    setup: {10, nil},
    regenerate_codes: {nil, 5},
    change_password: {nil, 5},
    transfer_ownership: {nil, 5}
  }

  @doc "`:ok` или ошибка RATE_LIMITED с `retry_after_ms`."
  @spec check(atom(), String.t(), String.t() | nil) :: :ok | {:error, Error.t()}
  def check(action, remote_ip, subject \\ nil) do
    {per_ip, per_subject} = Map.fetch!(@rules, action)

    with :ok <- hit({action, :ip, remote_ip}, per_ip),
         :ok <- hit({action, :subject, subject}, if(subject, do: per_subject)) do
      :ok
    end
  end

  defp hit(_key, nil), do: :ok

  defp hit(key, limit) do
    case RateLimit.hit(key, limit, @minute) do
      :ok ->
        :ok

      {:error, retry_after_ms} ->
        {:error,
         Error.new(:rate_limited, "слишком много попыток, повторите позже",
           retry_after_ms: retry_after_ms,
           rate_limit_scope: :command
         )}
    end
  end
end
