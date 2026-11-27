defmodule Kitsulan.Mutations do
  @moduledoc """
  Мутации клиентов (Ш5.3г, Р89): ответ на каждую — на срок журнала, чтобы
  повтор после обрыва ответил тем же, не выполняясь снова. Ключ — человек,
  клиент (устройство сессии или связь инстансов, Р100) и id мутации. Строка
  занимается до исполнения (заявка): копия, пришедшая по другому соединению,
  пока первая выполняется, не выполнится второй раз.
  """

  import Ecto.Query

  alias Kitsulan.Repo

  defmodule Row do
    @moduledoc false
    use Ecto.Schema

    @primary_key false
    schema "mutations" do
      field :user_id, :id, primary_key: true
      field :client_id, :id, primary_key: true
      field :mutation_id, Kitsulan.UInt64, primary_key: true
      field :kind, :string

      # Отпечаток вида и тела: тот же id с другим телом — не повтор.
      field :request_hash, :binary
      # Пусто — мутация выполняется (заявка).
      field :result, :binary
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  # Заявка без ответа дольше этого — выполнявший её процесс пропал: заявку
  # можно занять снова.
  @stale_ms 30_000

  @type claim :: :claimed | {:replay, binary()} | :in_progress | :mismatch

  @doc """
  Занять мутацию до исполнения (как `Kitsulan.Idempotency.claim/4` у HTTP):
  `:claimed` — выполнять этому процессу; `{:replay, ответ}` — уже выполнена;
  `:in_progress` — её выполняет другое соединение; `:mismatch` — этот id уже
  занят мутацией с другим телом (`request_hash`).
  """
  @spec claim(non_neg_integer(), non_neg_integer(), non_neg_integer(), atom(), binary()) ::
          claim()
  def claim(user_id, client_id, mutation_id, kind, request_hash) do
    now = DateTime.utc_now()

    entry = %{
      user_id: user_id,
      client_id: client_id,
      mutation_id: mutation_id,
      kind: Atom.to_string(kind),
      request_hash: request_hash,
      result: nil,
      inserted_at: now
    }

    case Repo.insert_all(Row, [entry], on_conflict: :nothing) do
      {1, _} ->
        :claimed

      {0, _} ->
        case Repo.one(by_key(user_id, client_id, mutation_id)) do
          # Уборка стёрла строку между вставкой и чтением — ещё раз.
          nil -> claim(user_id, client_id, mutation_id, kind, request_hash)
          row -> classify(row, request_hash, now)
        end
    end
  end

  @doc "Ответ занятой мутации (`MutationResult` в бинарном виде): повторы отдают его как есть."
  @spec complete(non_neg_integer(), non_neg_integer(), non_neg_integer(), binary()) :: :ok
  def complete(user_id, client_id, mutation_id, result) do
    Repo.update_all(by_key(user_id, client_id, mutation_id), set: [result: result])
    :ok
  end

  @doc "Освободить заявку: команда упала, не ответив, — повтор выполнится заново."
  @spec release(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: :ok
  def release(user_id, client_id, mutation_id) do
    Repo.delete_all(from r in by_key(user_id, client_id, mutation_id), where: is_nil(r.result))
    :ok
  end

  defp classify(%Row{request_hash: hash}, request_hash, _now) when hash != request_hash,
    do: :mismatch

  defp classify(%Row{result: nil} = row, _request_hash, now) do
    if DateTime.diff(now, row.inserted_at, :millisecond) > @stale_ms,
      do: take_over(row, now),
      else: :in_progress
  end

  defp classify(%Row{result: result}, _request_hash, _now), do: {:replay, result}

  # Занять зависшую заявку: из двух пришедших разом её получит один.
  defp take_over(row, now) do
    query =
      from r in by_key(row.user_id, row.client_id, row.mutation_id),
        where: is_nil(r.result) and r.inserted_at == ^row.inserted_at

    case Repo.update_all(query, set: [inserted_at: now]) do
      {1, _} -> :claimed
      {0, _} -> :in_progress
    end
  end

  defp by_key(user_id, client_id, mutation_id) do
    from r in Row,
      where: r.user_id == ^user_id and r.client_id == ^client_id,
      where: r.mutation_id == type(^mutation_id, Kitsulan.UInt64)
  end

  @doc "Убрать ответы старше `before` — уборка (`Kitsulan.Janitor`)."
  @spec drop_before(DateTime.t()) :: non_neg_integer()
  def drop_before(before) do
    {count, _} = Repo.delete_all(from r in Row, where: r.inserted_at < ^before)
    count
  end
end
