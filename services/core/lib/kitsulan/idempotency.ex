defmodule Kitsulan.Idempotency do
  @moduledoc """
  Хранилище ответов по `Idempotency-Key` создающих команд
  (docs/contracts/transport.md § 1.2). Ключ живёт 24 часа в пределах
  пользователя.

  Порядок: `claim/4` занимает ключ до выполнения команды; после успеха
  `complete/3` сохраняет ответ, после ошибки `release/2` освобождает ключ,
  чтобы повтор выполнился заново.
  """

  import Ecto.Query

  alias Kitsulan.Repo

  @ttl_s 24 * 60 * 60

  @type claim ::
          :claimed
          | {:replay, binary()}
          | :in_progress
          | :mismatch

  @doc "Занимает ключ или сообщает, что с ним уже было."
  @spec claim(non_neg_integer(), String.t(), String.t(), binary()) :: claim()
  def claim(user_id, key, procedure, request_hash) do
    # Запросы без схемы: столбец timestamp без зоны ждёт NaiveDateTime.
    now = NaiveDateTime.utc_now()

    entry = %{
      user_id: user_id,
      key: key,
      procedure: procedure,
      request_hash: request_hash,
      inserted_at: now
    }

    case Repo.insert_all("idempotency_keys", [entry], on_conflict: :nothing) do
      {1, _} ->
        :claimed

      {0, _} ->
        case Repo.one(
               from k in "idempotency_keys",
                 where: k.user_id == ^user_id and k.key == ^key,
                 select: %{
                   procedure: k.procedure,
                   request_hash: k.request_hash,
                   response: k.response,
                   inserted_at: k.inserted_at
                 }
             ) do
          nil ->
            claim(user_id, key, procedure, request_hash)

          %{inserted_at: inserted_at} = existing ->
            if NaiveDateTime.diff(now, inserted_at) > @ttl_s do
              release(user_id, key)
              claim(user_id, key, procedure, request_hash)
            else
              classify(existing, procedure, request_hash)
            end
        end
    end
  end

  @spec complete(non_neg_integer(), String.t(), binary()) :: :ok
  def complete(user_id, key, response) do
    Repo.update_all(by_key(user_id, key), set: [response: response])
    :ok
  end

  @spec release(non_neg_integer(), String.t()) :: :ok
  def release(user_id, key) do
    Repo.delete_all(by_key(user_id, key))
    :ok
  end

  defp classify(%{procedure: p, request_hash: h}, procedure, hash)
       when p != procedure or h != hash,
       do: :mismatch

  defp classify(%{response: nil}, _procedure, _hash), do: :in_progress
  defp classify(%{response: response}, _procedure, _hash), do: {:replay, response}

  defp by_key(user_id, key),
    do: from(k in "idempotency_keys", where: k.user_id == ^user_id and k.key == ^key)
end
